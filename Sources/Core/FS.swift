import Foundation
import Darwin

// MARK: - File system helpers (never follow symlinks)

enum FS {
    enum Kind: Equatable { case file, directory, symlink, other }

    /// `lstat`: the kind of the entry itself, not of what a symlink points to. nil if nothing is there.
    static func kind(_ path: String) -> Kind? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        switch st.st_mode & S_IFMT {
        case S_IFLNK: return .symlink
        case S_IFDIR: return .directory
        case S_IFREG: return .file
        default: return .other
        }
    }

    static func exists(_ path: String) -> Bool { kind(path) != nil }

    enum Presence { case present, gone, unknown }

    /// Whether `path` exists, for decisions of the kind "its folder is gone, so this is leftover".
    /// `gone` only when lstat says "no such file" and the drive it lives on is mounted; a path on an
    /// unplugged drive (`/Volumes/<x>` absent) or one lstat cannot read (permissions, I/O) is
    /// `unknown`, never `gone`.
    static func presence(_ path: String) -> Presence {
        var st = stat()
        if lstat(path, &st) == 0 { return .present }
        guard errno == ENOENT else { return .unknown }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.count >= 2, parts[0] == "Volumes" {
            var vst = stat()
            if lstat("/Volumes/" + parts[1], &vst) != 0 { return .unknown }
        }
        return .gone
    }
    static func isSymlink(_ path: String) -> Bool { kind(path) == .symlink }
    static func isDirectory(_ path: String) -> Bool { kind(path) == .directory }

    /// Modification time of the entry itself (lstat).
    static func mtime(_ path: String) -> Date? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
    }

    /// Newest mtime of `path` and everything below it, down to `maxDepth` levels. Does not descend
    /// into symlinked folders. Bounded so a huge tree costs at most `limit` entries.
    /// `skip`: names (files or folders) that say nothing about use, left out with what is inside them;
    /// with any, folder mtimes are left out too (a skipped file created or deleted bumps its folder)
    /// and the folder's own mtime is only the fallback when no other file is found.
    static func newestMtime(_ path: String, maxDepth: Int = 3, limit: Int = 50_000,
                            skip: ((String) -> Bool)? = nil) -> Date? {
        guard let root = mtime(path) else { return nil }
        guard isDirectory(path), maxDepth > 0 else { return root }
        if let skip {
            var newest: Date?
            var queue: [(String, Int)] = [(path, 0)]
            var seen = 0
            while let (dir, depth) = queue.popLast() {
                for n in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where !skip(n) {
                    seen += 1
                    if seen > limit { return newest ?? root }
                    let child = dir + "/" + n
                    switch kind(child) {
                    case .directory: if depth + 1 < maxDepth { queue.append((child, depth + 1)) }
                    case .file: if let m = mtime(child), newest == nil || m > newest! { newest = m }
                    default: break   // symlinks and others say nothing about use
                    }
                }
            }
            return newest ?? root
        }
        var newest = root
        var queue: [(String, Int)] = [(path, 0)]
        var seen = 0
        let fm = FileManager.default
        while let (dir, depth) = queue.popLast() {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for n in names {
                seen += 1
                if seen > limit { return newest }
                let child = dir + "/" + n
                if let m = mtime(child), m > newest { newest = m }
                if depth + 1 < maxDepth, kind(child) == .directory { queue.append((child, depth + 1)) }
            }
        }
        return newest
    }

    /// Newest mtime of `path` and everything below it, at any depth: for folders whose age alone decides. Files
    /// unpacked from an archive carry old dates, so only the newest says something. A folder that cannot be
    /// read counts with its own date. Symlinks are not followed.
    static func newestMtimeInTree(_ path: String) -> Date? {
        guard var newest = mtime(path) else { return nil }
        guard let dup = strdup(path) else { return newest }
        defer { free(dup) }
        var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return newest }
        defer { fts_close(fts) }
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            guard info != FTS_DP, info != FTS_ERR, info != FTS_NS, let sp = e.pointee.fts_statp else { continue }
            let t = sp.pointee.st_mtimespec
            newest = max(newest, Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1e9))
        }
        return newest
    }

    /// One walk of `path` (like `allocatedSize`) that also notes, for growth watching (SPEC §9.2),
    /// the largest regular files taking ≥ `bigFileMin` on disk and the size of each top-level child.
    /// Sizes are allocated bytes (`st_blocks × 512`): a sparse file counts what it really takes.
    static func measure(_ path: String, bigFileMin: Int64, keepFiles: Int = 5) -> MeasuredSize {
        guard let k = kind(path) else { return MeasuredSize(bytes: 0) }
        var st = stat()
        guard k == .directory else {
            guard lstat(path, &st) == 0 else { return MeasuredSize(bytes: 0) }
            let b = Int64(st.st_blocks) * 512
            let big = b >= bigFileMin && (st.st_mode & S_IFMT) == S_IFREG
                ? [BigFile(path: path, bytes: b, modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)))] : []
            return MeasuredSize(bytes: b, bigFiles: big)
        }
        return path.withCString { cpath -> MeasuredSize in
            guard let dup = strdup(cpath) else { return MeasuredSize(bytes: 0) }
            defer { free(dup) }
            var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return MeasuredSize(bytes: 0) }
            defer { fts_close(fts) }
            var total: Int64 = 0
            var linked = Set<UInt64>()
            // Top-level children arrive one after another (fts walks each subtree in full), so a
            // running sum per child is enough: no dictionary update per file.
            var children: [ChildSize] = []
            var child: String?
            var childBytes: Int64 = 0
            var big: [BigFile] = []
            while let e = fts_read(fts) {
                let info = Int32(e.pointee.fts_info)
                guard info != FTS_DP, info != FTS_DNR, info != FTS_ERR, info != FTS_NS,
                      let sp = e.pointee.fts_statp else { continue }
                if info == FTS_F, sp.pointee.st_nlink > 1, !linked.insert(UInt64(sp.pointee.st_ino)).inserted { continue }
                let b = Int64(sp.pointee.st_blocks) * 512
                total += b
                if e.pointee.fts_level == 1 {
                    if let c = child { children.append(ChildSize(name: c, bytes: childBytes)) }
                    child = (String(cString: e.pointee.fts_path) as NSString).lastPathComponent
                    childBytes = 0
                }
                childBytes += b
                if info == FTS_F, b >= bigFileMin {
                    big.append(BigFile(path: String(cString: e.pointee.fts_path), bytes: b,
                                       modified: Date(timeIntervalSince1970: TimeInterval(sp.pointee.st_mtimespec.tv_sec))))
                    if big.count > keepFiles * 4 { big = Array(big.sorted { $0.bytes > $1.bytes }.prefix(keepFiles)) }
                }
            }
            if let c = child { children.append(ChildSize(name: c, bytes: childBytes)) }
            let top = children.sorted { $0.bytes > $1.bytes }.prefix(3)
            return MeasuredSize(bytes: total, bigFiles: Array(big.sorted { $0.bytes > $1.bytes }.prefix(keepFiles)),
                                children: Array(top))
        }
    }

    /// Disk usage (allocated bytes) like `du`; does not follow symlinks.
    static func allocatedSize(_ path: String) -> Int64 {
        guard let k = kind(path) else { return 0 }
        var st = stat()
        guard k == .directory else { return lstat(path, &st) == 0 ? Int64(st.st_blocks) * 512 : 0 }
        // fts(3), like du: one lstat per entry, no URL objects (the FileManager enumerator took
        // minutes of system time and up to 1 GB of memory on large folders). Never follows symlinks,
        // never crosses into another volume, counts a hard-linked file once.
        return path.withCString { cpath -> Int64 in
            guard let dup = strdup(cpath) else { return 0 }
            defer { free(dup) }
            var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
            defer { fts_close(fts) }
            var total: Int64 = 0
            var linked = Set<UInt64>()
            while let e = fts_read(fts) {
                let info = Int32(e.pointee.fts_info)
                guard info != FTS_DP, info != FTS_DNR, info != FTS_ERR, info != FTS_NS,
                      let sp = e.pointee.fts_statp else { continue }
                if info == FTS_F, sp.pointee.st_nlink > 1, !linked.insert(UInt64(sp.pointee.st_ino)).inserted { continue }
                total += Int64(sp.pointee.st_blocks) * 512
            }
            return total
        }
    }

    /// Adds owner write (and search) permission to every folder under `path` the user owns and cannot
    /// write, so its contents can be deleted. fts(3) physical walk: never follows a symlink, never
    /// leaves the volume, never touches files. Returns how many folders were changed.
    @discardableResult
    static func makeFoldersWritable(_ path: String) -> Int {
        guard kind(path) == .directory else { return 0 }
        let uid = getuid()
        return path.withCString { cpath -> Int in
            guard let dup = strdup(cpath) else { return 0 }
            defer { free(dup) }
            var argv: [UnsafeMutablePointer<CChar>?] = [dup, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
            defer { fts_close(fts) }
            var changed = 0
            var rootDevice: dev_t?
            while let e = fts_read(fts) {
                guard Int32(e.pointee.fts_info) == FTS_D, let sp = e.pointee.fts_statp else { continue }
                // FTS_XDEV does not enter another volume but still returns its mount point: skip it.
                if rootDevice == nil { rootDevice = sp.pointee.st_dev }
                guard sp.pointee.st_dev == rootDevice else { continue }
                let mode = sp.pointee.st_mode
                guard sp.pointee.st_uid == uid, mode & (S_IRUSR | S_IWUSR | S_IXUSR) != (S_IRUSR | S_IWUSR | S_IXUSR) else { continue }
                if fchmodat(AT_FDCWD, e.pointee.fts_path, (mode & 0o7777) | S_IWUSR | S_IXUSR | S_IRUSR,
                            AT_SYMLINK_NOFOLLOW) == 0 { changed += 1 }
            }
            return changed
        }
    }

    /// realpath(3): resolves every symlink. nil if the path does not exist.
    static func realpath(_ path: String) -> String? {
        guard let r = Darwin.realpath(path, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// Lexical components of an absolute path. nil if not absolute or if it contains `.`/`..`.
    static func components(_ path: String) -> [String]? {
        guard path.hasPrefix("/") else { return nil }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if comps.contains(".") || comps.contains("..") { return nil }
        return comps
    }

    /// The path with every parent folder resolved, but the last component kept as is (so a symlink
    /// stays a symlink). nil when the parent folder cannot be resolved.
    static func canonical(_ path: String) -> String? {
        guard let comps = components(path) else { return nil }
        guard let last = comps.last else { return "/" }
        let parent = "/" + comps.dropLast().joined(separator: "/")
        guard let rp = realpath(parent) else { return nil }
        return (rp == "/" ? "" : rp) + "/" + last
    }

    /// Resolved path if it exists, else the lexical path. Used to compare paths that git prints.
    static func resolvedOrSelf(_ path: String) -> String {
        realpath(path) ?? path
    }
}

// MARK: - Path allowlist (SPEC §4.2)

struct PathAllowlist {
    enum Decision: Equatable {
        case allowed(String)   // canonical path
        case denied(String)    // reason
        var isAllowed: Bool { if case .allowed = self { return true } else { return false } }
    }

    /// Top-level system locations that can never be an allowed root, nor be under one.
    static let systemPrefixes = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/etc", "/var",
                                 "/private/etc", "/private/var", "/dev", "/cores", "/opt"]

    /// Folders directly in $HOME that are never acted on as a whole.
    static let protectedHomeChildren = ["Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music",
                                        "Applications", "Public", "Developer", ".Trash", ".claude", ".cursor", ".codex",
                                        ".gemini", ".config", ".ssh", ".gnupg", ".aws", ".npm", ".cache", ".local",
                                        // Package-manager homes: only cache folders inside them are acted on.
                                        ".yarn", ".yarn/berry", ".cargo", ".cargo/registry", ".cargo/git",
                                        "Library/Caches", "Library/pnpm", ".local/share", ".local/share/pnpm",
                                        "go", "go/pkg"]
    /// Folders in $HOME whose content is never acted on at all.
    static let protectedHomeTrees = [".ssh", ".gnupg", ".aws", "Library/Keychains", "Library/Mobile Documents",
                                     ".cargo/bin", ".rustup", "go/src", "go/bin"]

    let home: String
    let roots: [String]
    /// Folders whose top-level regular files are allowed (SPEC §4.8), even outside `roots`.
    let fileFolders: [String]
    /// The user's temporary folder, for Xcode's export folders directly in it (SPEC §4.2) and nothing else.
    let userTemp: String?

    /// - Parameters:
    ///   - home: the user's home folder (injectable for tests).
    ///   - projectFolders: folders the user chose; ignored if they are system locations or too short.
    ///   - allowTmp: whether `/private/tmp` is a root (orphaned worktrees live there).
    init(home: String, projectFolders: [String] = [], allowTmp: Bool = true, fileFolders: [String] = [],
         userTemp: String? = nil) {
        let h = FS.resolvedOrSelf(home)
        // Under HOME, or anywhere but a system location (a screenshot folder on another drive).
        self.fileFolders = fileFolders.map(FS.resolvedOrSelf).filter { f in
            guard let comps = FS.components(f), comps.count >= 2, f != h else { return false }
            if f.hasPrefix(h + "/") { return true }
            return !Self.systemPrefixes.contains(where: { f == $0 || f.hasPrefix($0 + "/") })
        }
        self.home = h
        self.userTemp = userTemp.map(FS.resolvedOrSelf)
        var r = [h]
        for f in projectFolders {
            let c = FS.resolvedOrSelf(f)
            guard let comps = FS.components(c), comps.count >= 2 else { continue }
            if Self.systemPrefixes.contains(where: { c == $0 || c.hasPrefix($0 + "/") }) { continue }
            r.append(c)
        }
        if allowTmp { r.append("/private/tmp") }
        var seen = Set<String>()
        roots = r.filter { seen.insert($0).inserted }
    }

    /// Why an action may not touch its paths, or nil. The repo a worktree action runs git in may be a project
    /// folder itself: git only changes its worktree records.
    func refusal(_ action: CleanAction) -> String? {
        var repo: String?
        switch action {
        case .gitWorktreeRemove(let r, _, _), .gitWorktreePrune(let r, _): repo = r
        default: break
        }
        for p in action.paths {
            if p == repo, let c = FS.canonical(p), c != home, c != "/private/tmp", roots.contains(c) { continue }
            if case .denied(let why) = check(p) { return "\(why): \(p)" }
        }
        return nil
    }

    func check(_ path: String) -> Decision {
        guard let lex = FS.components(path) else {
            return .denied(L("Not an absolute, normalized path"))
        }
        if lex.count < 3 { return .denied(L("Path has fewer than 3 components")) }
        guard let c = FS.canonical(path), let comps = FS.components(c) else {
            return .denied(L("Cannot resolve the parent folder"))
        }
        if comps.count < 3 { return .denied(L("Path has fewer than 3 components")) }
        if c == home { return .denied(L("Refusing to touch the home folder itself")) }
        if roots.contains(c) { return .denied(L("Refusing to touch a root folder itself")) }
        if comps.first == "Volumes", comps.count <= 2 { return .denied(L("Volume root")) }
        let rel = c.hasPrefix(home + "/") ? String(c.dropFirst(home.count + 1)) : nil
        if let rel {
            if Self.protectedHomeChildren.contains(rel) {
                return .denied(L("Protected folder in home"))
            }
            if Self.protectedHomeTrees.contains(where: { rel == $0 || rel.hasPrefix($0 + "/") }) {
                return .denied(L("Protected folder in home"))
            }
        }
        if fileFolders.contains((c as NSString).deletingLastPathComponent), FS.kind(c) == .file {
            return .allowed(c)
        }
        // One that is gone passes too: the re-check drops it, and the others are still cleaned.
        if let userTemp, XcodeExportFiles.hasExportName(c, in: userTemp), !FS.exists(c) || TempFolders.isOwnFolder(c) {
            return .allowed(c)
        }
        guard roots.contains(where: { c.hasPrefix($0 + "/") }) else {
            return .denied(L("Outside the allowed folders"))
        }
        return .allowed(c)
    }
}
