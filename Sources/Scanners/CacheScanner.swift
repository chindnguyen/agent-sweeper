import Foundation

/// SPEC §5.3. Caches and downloads that can be had again; every item uses `delete`.
struct CacheScanner: Scanner {
    let category = Category.caches

    /// Editor-style apps whose Chromium caches live in `Application Support/<folder>`.
    static let editorApps: [(folder: String, app: KnownApp)] = [("Cursor", .cursor), ("Code", .vscode), ("Windsurf", .windsurf)]
    static let editorCacheDirs = ["Cache", "CachedData", "CachedExtensionVSIXs", "GPUCache", "Code Cache", "logs"]
    static let claudeCacheDirs = ["Cache.noindex", "Cache", "Code Cache", "GPUCache"]
    static let playwrightBrowsers = ["chromium", "chromium_headless_shell", "firefox", "webkit", "ffmpeg"]

    /// Where a candidate comes from; decides its rule.
    enum Kind {
        case plain, npx, playwright, puppeteer, app(KnownApp), appReview(KnownApp)
        /// A package manager's download cache: `safe` (or `review` with a reason), `keep` while it runs.
        case tool(PackageTool, review: String?)
    }

    /// `path` is the item's identity; `paths` what `delete` removes (more than one only for Cargo).
    struct Candidate {
        var path: String; var title: String; var kind: Kind; var paths: [String]
        init(path: String, title: String, kind: Kind, paths: [String]? = nil) {
            self.path = path; self.title = title; self.kind = kind; self.paths = paths ?? [path]
        }
        var isTool: Bool { if case .tool = kind { return true } else { return false } }
    }

    func scan(_ ctx: ScanContext) async -> [CleanItem] {
        await offMain {
            let cands = Self.candidates(ctx)
            let procs = cands.contains(where: \.isTool) ? ProcessTable.read(runner: ctx.runner) : ProcessTable([])
            let items = cands.compactMap { Self.item($0, ctx, processes: procs) }
            return ctx.keepsItemsInUse ? ScanUtil.keepInUse(items, ctx.inUse) : items
        }
    }

    /// The Executor itself checks what is running, right before it deletes a cache.
    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        guard FS.exists(item.path) else { return .gone }
        guard let c = Self.candidates(ctx).first(where: { $0.path == item.path }) else { return .gone }
        let procs = c.isTool ? ProcessTable.read(runner: ctx.runner) : ProcessTable([])
        guard let cur = Self.item(c, ctx, processes: procs) else { return .gone }
        return .current(cur)
    }

    // MARK: Discovery

    /// - Parameter environment: nil = `ctx.environment`. Read for `PNPM_HOME`, `CARGO_HOME` and `HOMEBREW_CACHE`; a value is only
    ///   used when it points inside `ctx.home` (so a fake HOME is never escaped).
    static func candidates(_ ctx: ScanContext,
                           environment: [String: String]? = nil) -> [Candidate] {
        let environment = environment ?? ctx.environment
        var out: [Candidate] = []
        func addPath(_ p: String, _ title: String, _ kind: Kind) {
            // A real folder only: never a symlink to somewhere else, never listed twice.
            guard FS.isDirectory(p), !FS.isSymlink(p), !out.contains(where: { $0.path == p }) else { return }
            out.append(Candidate(path: p, title: title, kind: kind))
        }
        func add(_ rel: String, _ title: String, _ kind: Kind = .plain) {
            let p = ctx.path(rel)
            if FS.isDirectory(p) { out.append(Candidate(path: p, title: title, kind: kind)) }
        }
        /// `$NAME` + suffix when it is an absolute path strictly inside the scanned home.
        func envPath(_ name: String, _ suffix: String = "") -> String? {
            // A list variable (GOPATH=/a:/b) counts by its first entry, as the tool itself reads it.
            guard var v = environment[name]?.split(separator: ":").first.map(String.init), v.hasPrefix("/") else { return nil }
            while v.count > 1 && v.hasSuffix("/") { v.removeLast() }
            let p = v + suffix
            guard FS.components(p) != nil, p.hasPrefix(ctx.home + "/") else { return nil }
            return p
        }
        add(".npm/_cacache", "npm cache")
        let npx = ctx.path(".npm/_npx")
        for h in ScanUtil.list(npx) where FS.isDirectory(npx + "/" + h) {
            out.append(Candidate(path: npx + "/" + h, title: "npx " + npxName(npx + "/" + h, hash: h), kind: .npx))
        }
        let pw = ctx.path("Library/Caches/ms-playwright")
        for n in ScanUtil.list(pw) where FS.isDirectory(pw + "/" + n) && playwrightParts(n) != nil {
            out.append(Candidate(path: pw + "/" + n, title: "Playwright " + n, kind: .playwright))
        }
        add(".cache/uv", "uv cache")
        add("Library/Caches/pip", "pip cache")
        add(".cache/puppeteer", "Puppeteer", .puppeteer)

        let claudeSupport = "Library/Application Support/Claude/"
        for d in claudeCacheDirs { add(claudeSupport + d, "Claude · " + d, .app(.claude)) }
        add("Library/Caches/com.anthropic.claudefordesktop.ShipIt", "Claude · ShipIt", .app(.claude))
        add("Library/Caches/claude-cli-nodejs", "Claude · claude-cli-nodejs", .app(.claude))
        add(claudeSupport + "simulator-builds", "Claude · simulator-builds", .appReview(.claude))

        for (folder, app) in editorApps {
            for d in editorCacheDirs { add("Library/Application Support/\(folder)/\(d)", "\(app.displayName) · \(d)", .app(app)) }
        }

        // Package managers (one item each; never their binaries or config).
        addPath(ctx.path("Library/Caches/Yarn"), "Yarn cache", .tool(.yarn, review: nil))
        addPath(ctx.path(".yarn/berry/cache"), "Yarn Berry cache",
                .tool(.yarn, review: L("Yarn PnP projects read from this cache and break until yarn install")))
        let pnpmStore = L("Projects hard-link into this store; the next install downloads everything again")
        for p in [ctx.path("Library/pnpm/store"), envPath("PNPM_HOME", "/store"), ctx.path(".local/share/pnpm/store")]
            .compactMap({ $0 }) {
            addPath(p, "pnpm store", .tool(.pnpm, review: pnpmStore))
        }
        addPath(ctx.path("Library/Caches/pnpm"), "pnpm cache", .tool(.pnpm, review: nil))
        addPath(ctx.path("Library/Caches/org.swift.swiftpm"), "SwiftPM cache", .tool(.swiftpm, review: nil))
        let cargoHome = envPath("CARGO_HOME") ?? ctx.path(".cargo")
        let cargo = ["registry/cache", "registry/src", "git/db"].map { cargoHome + "/" + $0 }
            .filter { FS.isDirectory($0) && !FS.isSymlink($0) }
        if let first = cargo.first {
            out.append(Candidate(path: first, title: "Cargo registry", kind: .tool(.cargo, review: nil), paths: cargo))
        }
        addPath(ctx.path("Library/Caches/Homebrew"), "Homebrew cache", .tool(.homebrew, review: nil))
        if let p = envPath("HOMEBREW_CACHE") { addPath(p, "Homebrew cache", .tool(.homebrew, review: nil)) }
        // Go: downloaded modules (read-only files; the Executor makes them writable to delete) and
        // the build cache. Both come back on the next build.
        // A folder only counts when it looks like Go made it, so a variable pointing somewhere else
        // (GOMODCACHE=~/go) never offers a whole folder of code.
        let goModCache = envPath("GOMODCACHE") ?? envPath("GOPATH", "/pkg/mod") ?? ctx.path("go/pkg/mod")
        if isGoModCache(goModCache) { addPath(goModCache, "Go module cache", .tool(.go, review: nil)) }
        let goBuildCache = envPath("GOCACHE") ?? ctx.path("Library/Caches/go-build")
        if isGoBuildCache(goBuildCache) { addPath(goBuildCache, "Go build cache", .tool(.go, review: nil)) }
        return out
    }

    /// Go's module cache: has `cache/download`, and no `src` (that would be a GOPATH with code in it).
    static func isGoModCache(_ p: String) -> Bool {
        FS.isDirectory(p + "/cache/download") && !FS.exists(p + "/src") && !FS.exists(p + "/.git")
    }

    /// Go's build cache: the `trim.txt` or `README` Go writes at its top, and the hex-named shards.
    static func isGoBuildCache(_ p: String) -> Bool {
        (FS.exists(p + "/trim.txt") || FS.exists(p + "/README")) && !FS.exists(p + "/.git")
            && ScanUtil.list(p).contains { $0.count == 2 && $0.allSatisfy(\.isHexDigit) }
    }

    /// `chromium_headless_shell-1208` → ("chromium_headless_shell", 1208).
    static func playwrightParts(_ name: String) -> (browser: String, rev: Int)? {
        guard let dash = name.lastIndex(of: "-"), let rev = Int(name[name.index(after: dash)...]) else { return nil }
        let b = String(name[..<dash])
        return playwrightBrowsers.contains(b) ? (b, rev) : nil
    }

    /// Package names from `<hash>/package.json` `dependencies`; the hash if unreadable.
    static func npxName(_ dir: String, hash: String) -> String {
        guard let j = ScanUtil.json(dir + "/package.json") as? [String: Any],
              let deps = j["dependencies"] as? [String: Any], !deps.isEmpty else { return hash }
        return deps.keys.sorted().joined(separator: ", ")
    }

    // MARK: Classification

    static func item(_ c: Candidate, _ ctx: ScanContext, processes: ProcessTable = ProcessTable([])) -> CleanItem? {
        var safety = Safety.safe
        var reason = L("Regenerates by itself")
        var owners: [String] = []
        switch c.kind {
        case .plain:
            break
        case .npx:
            reason = L("Downloaded again on next npx run")
        case .playwright:
            guard let (browser, rev) = playwrightParts((c.path as NSString).lastPathComponent) else { return nil }
            let dir = (c.path as NSString).deletingLastPathComponent
            let newest = ScanUtil.list(dir).compactMap(playwrightParts).filter { $0.browser == browser }.map(\.rev).max() ?? rev
            if rev >= newest {
                safety = .keep; reason = L("Newest \(browser) revision")
            } else {
                let links = PlaywrightLinks(cache: dir)
                if let user = links.user(of: browser, rev) {
                    safety = .review
                    let owner = PlaywrightLinks.ownerName(user.package)
                    reason = PlaywrightLinks.isPython(user.package)
                        ? L("\(owner) needs it; get it back with playwright install")
                        : L("\(owner) needs it; get it back with npx playwright install")
                } else if links.unreadable {
                    safety = .review; reason = L("Could not check which projects need this browser")
                } else {
                    reason = L("Older than \(browser)-\(String(newest))")   // a build number: no digit grouping
                }
            }
        case .puppeteer:
            safety = .review
            reason = L("Not downloaded again by itself; get it back with npx puppeteer browsers install")
        case .app(let app), .appReview(let app):
            owners = [app.bundleID]
            if ctx.runningOwner(owners) != nil {
                safety = .keep; reason = L("\(app.displayName) is open")
            } else if case .appReview = c.kind {
                safety = .review; reason = L("Builds made by \(app.displayName); check before removing")
            } else {
                reason = L("\(app.displayName) cache, regenerates")
            }
        case .tool(let tool, let review):
            if processes.isRunning(tool) {
                safety = .keep; reason = L("\(tool.displayName) is running")
            } else if let review {
                safety = .review; reason = review
            } else {
                reason = L("Downloaded again on next install")
            }
        }
        return CleanItem(id: c.path, category: .caches, title: c.title, path: c.path, repoPath: nil,
                         safety: safety, reason: reason, bytes: nil,
                         lastUsed: c.paths.compactMap { FS.newestMtime($0, maxDepth: 2) }.max(),
                         action: safety == .keep ? nil : .delete(c.paths), ownerBundleIDs: owners)
    }
}

// MARK: - Package managers

/// A package manager whose download cache is listed (SPEC §5.3). Its cache is kept while it runs.
enum PackageTool: String, CaseIterable {
    case yarn, pnpm, swiftpm, cargo, homebrew, go

    var displayName: String {
        switch self {
        case .yarn: return "Yarn"
        case .pnpm: return "pnpm"
        case .swiftpm: return "SwiftPM"
        case .cargo: return "Cargo"
        case .homebrew: return "Homebrew"
        case .go: return "Go"
        }
    }

    /// Script runners whose second argument names the tool (`node …/yarn.js install`).
    static let interpreters: Set<String> = ["node", "bun", "deno"]

    /// Does this `ps` command line belong to the tool?
    func matches(_ args: String) -> Bool {
        let exe = ProcessTable.executableName(args)
        let tokens = args.split(separator: " ").map(String.init)
        let script = tokens.count > 1 && Self.interpreters.contains(exe) ? (tokens[1] as NSString).lastPathComponent : ""
        switch self {
        case .yarn:
            return ["yarn", "yarnpkg"].contains(exe) || ["yarn", "yarn.js", "yarn.cjs", "yarnpkg"].contains(script)
                || (script.hasPrefix("yarn-") && script.hasSuffix(".cjs"))   // Berry: .yarn/releases/yarn-4.x.cjs
        case .pnpm:
            return ["pnpm", "pnpx"].contains(exe) || ["pnpm", "pnpm.cjs", "pnpm.js", "pnpx", "pnpx.cjs"].contains(script)
        case .swiftpm:
            // Xcode builds resolve packages too, so any xcodebuild counts.
            let sub = tokens.count > 1 ? tokens[1] : ""
            return ["swift-build", "swift-package", "swift-test", "swift-run", "xcodebuild"].contains(exe)
                || (exe == "swift" && ["build", "package", "test", "run"].contains(sub))
        case .cargo:
            return exe == "cargo"
        case .homebrew:
            return exe == "brew" || args.contains("/Library/Homebrew/brew.")   // brew.sh / brew.rb
        case .go:
            // gopls (editors) reads the module cache all the time, like a build does.
            return ["go", "gopls"].contains(exe)
        }
    }
}

extension ProcessTable {
    func isRunning(_ tool: PackageTool) -> Bool { entries.values.contains { tool.matches($0.args) } }
}
