import Foundation

/// SPEC §5.4: what a DerivedData folder holds that may be deleted, and what in it stays.
enum DerivedDataParts {
    /// What Xcode writes at the top of a DerivedData folder. In a checkout, anything else there is someone's
    /// (`-resultBundlePath`, a log, an archive) and stays. `Build` and `info.plist` last: until the rest is
    /// gone, the folder is still recognized.
    static let xcodeEntries = ["Index", "Index.noindex", "TextIndex", "Logs", "SourcePackages",
                               "ModuleCache", "ModuleCache.noindex", "SDKStatCaches.noindex",
                               "SDKExplicitPrecompiledModules", "CompilationCache.noindex", "Build", "info.plist"]
    /// The same for `Build`.
    static let buildEntries = ["Intermediates", "Intermediates.noindex", "ProfileData", "Products"]

    /// The paths to delete: the folder itself when nothing in it stays. Empty when only `info.plist` would go.
    /// dSYMs in `Build` always stay (needed to read the crash logs of a build that was shipped).
    /// `inCheckout`: the folder is among the user's files, so what Xcode did not write stays too.
    /// Throws `Unreadable`: what cannot be read may hold a dSYM, and deleting would first make it writable.
    static func deletable(_ path: String, inCheckout: Bool) throws -> [String] {
        let entries = try names(path)
        // The disk ignores case.
        let buildName = entries.first { $0.lowercased() == "build" } ?? "Build"
        let parts = inCheckout
            ? xcodeEntries.filter { entries.contains($0) && ($0 != "Logs" || holdsOnlyXcodeLogs(path + "/Logs")) }
            : entries.filter { ![buildName, "info.plist"].contains($0) } + [buildName, "info.plist"].filter(entries.contains)
        let build = path + "/" + buildName
        let inBuild = try deletableInBuild(build, of: path, inCheckout: inCheckout)
        if parts.count == entries.count, inBuild == [build] { return [path] }
        let paths = parts.flatMap { $0 == buildName ? inBuild : [path + "/" + $0] }
        return paths == [path + "/info.plist"] ? [] : paths
    }

    private static func deletableInBuild(_ build: String, of path: String, inCheckout: Bool) throws -> [String] {
        // A link: only the link goes.
        guard FS.isDirectory(build) else { return [build] }
        let entries = try names(build)
        let own = inCheckout ? entries.filter(buildEntries.contains) : entries
        let symbols = try dSYMs(in: build, of: path)
        if own.count == entries.count, symbols.isEmpty { return [build] }
        func without(_ p: String) throws -> [String] {
            if symbols.contains(p) { return [] }
            guard symbols.contains(where: { $0.hasPrefix(p + "/") }) else { return [p] }
            return try names(p).flatMap { try without(p + "/" + $0) }
        }
        return try own.flatMap { try without(build + "/" + $0) }
    }

    /// The dSYMs in `Build`, at any depth. Not the copies Xcode makes of those that come with a binary
    /// package: they are downloaded again with it.
    private static func dSYMs(in build: String, of path: String) throws -> [String] {
        let built = try dSYMs(in: build)
        guard !built.isEmpty else { return [] }
        // Unreadable: nothing counts as a copy.
        let downloaded = Dictionary(grouping: (try? dSYMs(in: path + "/SourcePackages/artifacts")) ?? []) { ($0 as NSString).lastPathComponent }
        return built.filter { b in
            !(downloaded[(b as NSString).lastPathComponent] ?? []).contains { FileManager.default.contentsEqual(atPath: $0, andPath: b) }
        }
    }

    private static func dSYMs(in dir: String) throws -> [String] {
        guard FS.isDirectory(dir) else { return [] }
        var out: [String] = [], queue = [dir]
        while let d = queue.popLast() {
            guard let found = FS.subfolders(d) else { throw Unreadable(path: d) }
            for name in found.folders {
                if name.lowercased().hasSuffix(".dsym") { out.append(d + "/" + name) } else { queue.append(d + "/" + name) }
            }
        }
        return out
    }

    struct Unreadable: Error {
        var path: String
        var reason: String { L("could not look inside \((path as NSString).lastPathComponent)") }
    }

    private static func names(_ dir: String) throws -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { throw Unreadable(path: dir) }
        return names.filter { $0 != ".DS_Store" }.sorted()
    }

    /// False when `Logs` holds anything but build logs: test results, or a file of the user's. Links inside
    /// are not Xcode's; when `Logs` itself is one, only the link goes.
    private static func holdsOnlyXcodeLogs(_ logs: String) -> Bool {
        guard FS.isDirectory(logs) else { return FS.isSymlink(logs) }
        var queue = [logs]
        while let dir = queue.popLast() {
            // A folder that cannot be read may hold anything.
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return false }
            for name in names where name != ".DS_Store" {
                let p = dir + "/" + name
                switch FS.kind(p) {
                case .directory? where !name.lowercased().hasSuffix(".xcresult"): queue.append(p)
                case .file? where name == "LogStoreManifest.plist" || name.hasSuffix(".xcactivitylog"): break
                default: return false
                }
            }
        }
        return true
    }
}
