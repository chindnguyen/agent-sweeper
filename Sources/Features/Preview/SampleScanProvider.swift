import Foundation

/// Sample data that mirrors docs/design/*.dc.html, for tests and snapshots.
///
/// Safety: every path an action could touch lives under `sampleHome` (`/Users/agent-sweeper-sample`),
/// which does not exist and is outside the real HOME, and simulator UDIDs are made up. Any clean
/// started from this data still goes through the Executor, whose allowlist refuses those paths and
/// which cannot re-check simulators, so nothing on disk can change. Kept items have no action at all.
final class SampleScanProvider: ScanProvider {
    static let sampleHome = "/Users/agent-sweeper-sample"
    static let sources = "/Volumes/External/code"

    let isSample = true
    var displayHome: String { Self.sampleHome }
    /// Delay between categories when streaming, to show cards filling in. 0 in tests.
    var stepDelay: TimeInterval
    let now: Date
    private let started = Date()

    init(stepDelay: TimeInterval = 0.5, now: Date = Date()) {
        self.stepDelay = stepDelay
        self.now = now
    }

    func scan(categories: [Category]) -> AsyncStream<UIScanEvent> {
        let scans = allScans()
        let delay = stepDelay
        return AsyncStream { cont in
            let task = Task {
                for c in categories { cont.yield(.started(c)) }
                for c in categories {
                    if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    if Task.isCancelled { break }
                    if let s = scans.first(where: { $0.category == c }) { cont.yield(.finished(s)) }
                }
                cont.yield(.completed(Date()))
                cont.finish()
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Sample free space: 19.8 GB, shrinking while an imaginary agent build writes ~8 MB/s, so the
    /// overview's live reading moves the way it would on a busy machine.
    func diskStatus() -> DiskStatus? {
        let drift = Int64(max(0, Date().timeIntervalSince(started)) * 8_000_000)
        return DiskStatus(name: "Macintosh HD", totalBytes: 995 * GB, freeBytes: 19_800_000_000 - drift, others: [("External", 51 * GB)])
    }

    /// 30 days of made-up samples ending at `now`: free space sliding from ~33 GB to ~14.6 GB, with
    /// this morning's worktree clean giving 5.6 GB back, and a scan every other day for sparklines.
    func makeTrendStore() -> TrendStore {
        var out: [TrendSample] = []
        let hours = 30 * 24
        let cleanAt = Calendar(identifier: .gregorian).date(bySettingHour: 8, minute: 20, second: 0, of: now) ?? now
        let finals: [Category: Double] = [.simulators: 140, .caches: 32.2, .sessions: 8.5, .build: 1.9, .worktrees: 0, .agentData: 6.5]
        let starts: [Category: Double] = [.simulators: 104, .caches: 27.5, .sessions: 7.6, .build: 2.6, .worktrees: 6, .agentData: 6.5]
        for h in stride(from: hours, through: 1, by: -3) {
            let date = now.addingTimeInterval(-Double(h) * 3600)
            let t = 1 - Double(h) / Double(hours)                         // 0 → 1 over the month
            var gb = 33.0 - 18.4 * t - 1.2 * sin(Double(h) / 9)           // steady slide with daily wobble
            if date >= cleanAt { gb += 5.6 }
            var values: [String: Double]? = nil
            if h % 48 == 0 {
                values = [:]
                for c in finals.keys {
                    let a = starts[c]!, b = finals[c]!
                    if c == .worktrees {
                        values![TrendMath.key(c, bytes: false)] = date >= cleanAt ? 0 : (a + 32 * t).rounded()
                    } else {
                        values![TrendMath.key(c, bytes: true)] = (a + (b - a) * t) * 1e9
                    }
                }
            }
            out.append(TrendSample(date: date, freeBytes: Int64(max(gb, 12) * 1e9), categoryValues: values))
        }
        return TrendStore(url: nil, seed: out)
    }

    /// No real folders are watched for sample data. Twenty seconds after the window opens the
    /// build cache "changes", to show the card's changed state.
    func watchChanges(_ categories: [Category], onChange: @escaping (Category) -> Void) -> AnyObject? {
        guard categories.contains(.build) else { return nil }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 20)
        t.setEventHandler { onChange(.build) }
        t.resume()
        return t
    }

    /// Sample data only: never the real history file.
    func allHistory() -> [HistoryEntry] { recentHistory() }

    func recentHistory() -> [HistoryEntry] {
        let cal = Calendar(identifier: .gregorian)
        let at = cal.date(bySettingHour: 8, minute: 20, second: 0, of: now) ?? now
        let names = ["lucid-lewin-ea103d", "billing-banner-2b91fe", "funnel-preview-77ac10", "cdp-sync-fix-0e4c2a"]
        var out: [HistoryEntry] = []
        for i in 0..<4 {
            out.append(HistoryEntry(date: at, category: .worktrees, path: "\(Self.sources)/ai-infra/.claude/worktrees/missing-\(i)",
                                    action: .gitWorktreePrune, bytes: nil, result: .done, reason: L("Pruned"), trigger: .manual))
        }
        for i in 0..<38 {
            let repo = ["funnel-app", "acme-cdp", "demo-app", "pixel-lab", "flowkit", "ai-toolkit"][i % 6]
            out.append(HistoryEntry(date: at, category: .worktrees,
                                    path: "\(Self.sources)/\(repo)/.claude/worktrees/\(names[i % names.count])-\(i)",
                                    action: .gitWorktreeRemove, bytes: nil, result: .done, reason: L("Worktree removed"), trigger: .manual))
        }
        return out
    }

    // MARK: - Data

    private let GB: Int64 = 1_000_000_000
    private let MB: Int64 = 1_000_000
    private var home: String { Self.sampleHome }

    private func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

    static let repos: [String: RepoInfo] = {
        func r(_ name: String, _ branch: String, _ remote: String) -> (String, RepoInfo) {
            let path = "\(sources)/\(name)"
            return (path, RepoInfo(path: path, remote: "git@github.com:\(remote).git", branch: branch))
        }
        return Dictionary(uniqueKeysWithValues: [
            r("funnel-app", "production", "acme/funnel-app"),
            r("demo-app", "main", "acme/demo-app"),
            r("acme-cdp", "main", "acme/storefront"),
            r("pixel-lab", "chore/app-name-match-listing", "acme/pixel-lab"),
            r("agent-sweeper", "main", "chindnguyen/agent-sweeper"),
            r("notes-brain", "main", "acme/notes-brain"),
            r("coffee-shop", "main", "chindnguyen/coffee-shop"),
            r("flowkit", "main", "acme/flowkit"),
            r("builder-app", "main", "acme/builder-app"),
            r("docs-platform", "main", "acme/docs-platform"),
            r("ai-toolkit", "main", "acme/ai-toolkit"),
        ])
    }()

    private func repo(_ name: String) -> String { "\(Self.sources)/\(name)" }

    func allScans() -> [CategoryScan] {
        [simulators(), caches(), sessions(), build(), worktrees(), agentData(), installers(), screenshots()]
    }

    /// The sample shows every category, the user's files included.
    /// Every category starts on in the preview, your files included; snapshots turn some off.
    private var enabled = Set(Category.diskCategories)
    var enabledCategories: Set<Category> { enabled }
    func setEnabled(_ c: Category, _ on: Bool) { if on { enabled.insert(c) } else { enabled.remove(c) } }

    /// Deterministic pseudo-random sizes so totals stay stable between runs.
    private func spread(_ total: Int64, _ n: Int, seed: Int) -> [Int64] {
        guard n > 0 else { return [] }
        var w: [Double] = []
        var x = UInt64(seed &* 2_654_435_761 &+ 1)
        for _ in 0..<n {
            x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            w.append(0.5 + Double(x >> 40) / Double(1 << 24))
        }
        let sum = w.reduce(0, +)
        return w.map { Int64(Double(total) * $0 / sum) }.sorted(by: >)
    }

    private func hex(_ i: Int) -> String { String(format: "%06x", (i &* 0x9E3779B1) & 0xFFFFFF) }

    // Screen 2
    func simulators() -> CategoryScan {
        let cat = Category.simulators
        var items: [CleanItem] = []
        var details: [String: String] = [:]
        let task = L("task-style name, likely created by an agent")
        let installed = L("installed DemoBudget")
        let named: [(String, Int64, Double, String, String?)] = [
            ("iPhone 17 DemoStore", 11_400 * MB, 2, "4DC44ABD", nil),
            ("Hu-parent", 5_300 * MB, 0, "0556250C", nil),
            ("iPhone Duo", 5_100 * MB, 1, "7F144C47", L("same name as worktree iphone-duo")),
            ("iPhone 17 DemoQuickAdd", 5_100 * MB, 1, "F5F16A43", nil),
            ("iPhone 17 DemoReports", 4_100 * MB, 2, "A1C2E3F4", nil),
            ("iPhone 17 DemoRealtime", 4_000 * MB, 2, "B7D9E1A2", nil),
        ]
        let more = spread(35_000 * MB, 16, seed: 7)
        var all = named
        let tasks = ["HuBudget", "HuWidget", "HuOnboard", "HuSync", "HuExport", "HuCharts", "HuLogin", "HuPush",
                     "HuShare", "HuDarkMode", "HuA11y", "HuSearch", "HuNotes", "HuGoals", "HuStore2", "HuIntents"]
        for (i, t) in tasks.enumerated() { all.append(("iPhone 17 \(t)", more[i], Double(2 + i % 9), String(format: "%08X", 0x1000_0000 + i * 7919), nil)) }
        for (i, s) in all.enumerated() {
            let udid = s.3 + "-\(String(format: "%04X", i * 31 + 4096))-4\(String(format: "%03X", i * 13))-8\(String(format: "%03X", i * 17))-\(String(format: "%012X", 0xA0000000 + i * 104_729))"
            let runtime = s.0 == "iPhone Duo" ? "iOS 27.1" : "iOS 27.0"
            let reason = [task, installed].joined(separator: " · ")
            let item = CleanItem(id: udid, category: cat, title: s.0,
                                 path: "\(home)/Library/Developer/CoreSimulator/Devices/\(udid)",
                                 repoPath: repo("demo-app"), safety: .review, reason: reason, bytes: s.1,
                                 lastUsed: daysAgo(s.2), action: .simctlDelete(udid: udid),
                                 simulator: SimulatorUsage(booted: false, runtime: runtime, isAvailable: true, installed: ["DemoBudget"]))
            items.append(item)
            details[udid] = "\(runtime) · \(installed) · \(s.4 ?? task)"
        }
        let defaults = ["iPhone 17", "iPhone 17 Pro", "iPhone 17 Pro Max", "iPhone Air", "iPhone 16e", "iPad Pro 13-inch (M5)",
                        "iPad Air 11-inch (M3)", "iPad mini (A17 Pro)", "iPhone 16", "iPhone 16 Plus", "iPhone 16 Pro",
                        "iPhone 16 Pro Max", "iPhone SE (3rd generation)", "iPad (A16)", "iPad Pro 11-inch (M5)",
                        "Apple Watch Series 11 (46mm)", "Apple Watch Ultra 3", "Apple TV 4K (3rd generation)",
                        "Apple Vision Pro", "iPhone 15", "iPhone 15 Pro", "iPad (A16)"]
        let ksizes = spread(70_000 * MB, defaults.count, seed: 3)
        for (i, name) in defaults.enumerated() {
            let udid = String(format: "%08X-0000-4000-8000-%012X", 0xC000_0000 + i * 104_729, i * 7_777_777)
            // Two running devices: one held by Claude's simulator panel and a test run, one nobody holds.
            let booted = i < 2
            let reason = booted ? L("Running") : L("Xcode default device")
            // The last one is a second iPad (A16) on an older runtime: Xcode makes one set per runtime.
            let runtime = name.hasPrefix("Apple Watch") ? "watchOS 27.0" : name.hasPrefix("Apple TV") ? "tvOS 27.0"
                : name.hasPrefix("Apple Vision") ? "visionOS 27.0" : i == defaults.count - 1 ? "iOS 26.4" : "iOS 27.0"
            var usage: SimulatorUsage = i == 0
                ? SimulatorUsage(booted: true,
                                 clients: [SimulatorClient(name: "Claude", recognized: true, pids: [52048]),
                                           SimulatorClient(name: "xcodebuild test (Claude Code)", recognized: true, pids: [60011])],
                                 apps: [SimulatorRunningApp(name: "DemoBudget", bundleID: "com.example.demobudget", repoPath: repo("demo-app"))])
                : SimulatorUsage(booted: booted)
            usage.runtime = runtime
            usage.isAvailable = true
            usage.installed = []
            items.append(CleanItem(id: udid, category: cat, title: name,
                                   path: "\(home)/Library/Developer/CoreSimulator/Devices/\(udid)",
                                   repoPath: nil, safety: .keep, reason: reason, bytes: i == 2 ? 25_100 * MB : ksizes[i],
                                   lastUsed: daysAgo(Double(i % 12)), action: nil, simulator: usage))
            details[udid] = runtime + " · " + (SimulatorUsageCopy.line(usage) ?? reason)
        }
        return CategoryScan(category: cat, items: items, repos: Self.repos,
                            summary: L("44 simulators. 22 belong to the demo-app repo (DemoStore, DemoQuickAdd…), likely created by agents for testing."),
                            details: details,
                            noRepoTitle: L("No repo"),
                            noRepoSubtitle: L("Xcode's default devices, no app from any repo"))
    }

    // Screen 10
    func caches() -> CategoryScan {
        let cat = Category.caches
        var items: [CleanItem] = []
        var details: [String: String] = [:]
        var hints: [String: FolderHint] = [:]
        let npmHint = FolderHint(id: "npm", title: "npm", subtitle: "~/.npm · " + L("npx, MCP servers and agent CLIs"))
        let pwHint = FolderHint(id: "playwright", title: "Playwright",
                                subtitle: "~/Library/Caches/ms-playwright · " + L("browsers for agent-browser and Playwright MCP"))
        let claudeHint = FolderHint(id: "claude", title: "Claude", subtitle: "~/Library/Application Support/Claude · Cache.noindex, ShipIt, simulator-builds")
        let cursorHint = FolderHint(id: "cursor", title: "Cursor", subtitle: "~/Library/Application Support/Cursor · Cache, CachedData, logs")

        func add(_ title: String, _ path: String, _ bytes: Int64, _ last: Double?, _ detail: String, _ hint: FolderHint,
                 safety: Safety = .safe, reason: String? = nil, owner: String? = nil) {
            let item = CleanItem(id: path, category: cat, title: title, path: path, repoPath: nil, safety: safety,
                                 reason: reason ?? detail, bytes: bytes, lastUsed: last.map(daysAgo),
                                 action: safety == .keep ? nil : .delete([path]), ownerBundleIDs: owner.map { [$0] } ?? [])
            items.append(item)
            details[path] = detail
            hints[path] = hint
        }

        add("_cacache", "\(home)/.npm/_cacache", 21_800 * MB, nil,
            L("Downloaded npm packages · npm fetches them again when needed"), npmHint)
        let npx: [(String, Int64, Double)] = [("@mermaid-js/mermaid-cli", 442 * MB, 22), ("@anthropic-ai/claude-code", 332 * MB, 9),
                                              ("@shopify/dev-mcp", 290 * MB, 14), ("mongodb-mcp-server", 240 * MB, 31)]
        let restNames = ["@playwright/mcp", "@modelcontextprotocol/server-filesystem", "@upstash/context7-mcp", "firecrawl-mcp",
                         "@sentry/mcp-server", "chrome-devtools-mcp", "@figma/mcp", "supabase-mcp", "@notionhq/notion-mcp-server",
                         "@vercel/mcp", "@linear/mcp", "slack-mcp-server", "@stripe/mcp", "@cloudflare/mcp-server-cloudflare",
                         "@aws/mcp", "github-mcp-server", "@browserbasehq/mcp", "puppeteer-mcp", "postgres-mcp", "redis-mcp",
                         "@google/gemini-cli", "@openai/codex", "repomix", "tsx", "turbo", "vite", "create-next-app", "degit",
                         "serve", "http-server", "prettier", "eslint", "typescript", "wrangler", "vercel", "netlify-cli",
                         "@biomejs/biome"]
        let restSizes = spread(1_196 * MB, restNames.count, seed: 11)
        var all = npx
        for (i, n) in restNames.enumerated() { all.append((n, restSizes[i], Double(3 + (i * 5) % 40))) }
        for (i, p) in all.enumerated() {
            add(p.0, "\(home)/.npm/_npx/\(hex(i + 100))\(hex(i + 7))", p.1, p.2, "_npx · " + L("run through npx"), npmHint)
        }
        let pw: [(String, Int64)] = [("chromium-1234", 356 * MB), ("chromium-1208", 330 * MB), ("chromium_headless_shell-1208", 160 * MB),
                                     ("firefox-1509", 98 * MB), ("webkit-2248", 56 * MB)]
        for p in pw {
            let browser = p.0.components(separatedBy: "-").first ?? p.0
            let latest = ["chromium": "chromium-1248", "chromium_headless_shell": "chromium_headless_shell-1248", "firefox": "firefox-1538", "webkit": "webkit-2336"][browser] ?? ""
            add(p.0, "\(home)/Library/Caches/ms-playwright/\(p.0)", p.1, nil,
                L("Old build, \(latest) is installed"), pwHint)
        }
        let claudeOpen = L("Claude is open")
        let claude: [(String, String, Int64)] = [("Cache.noindex", "Library/Application Support/Claude/Cache.noindex", 2_100 * MB),
                                                 ("simulator-builds", "Library/Application Support/Claude/simulator-builds", 1_400 * MB),
                                                 ("ShipIt", "Library/Caches/com.anthropic.claudefordesktop.ShipIt", 610 * MB),
                                                 ("Code Cache", "Library/Application Support/Claude/Code Cache", 220 * MB),
                                                 ("GPUCache", "Library/Application Support/Claude/GPUCache", 90 * MB),
                                                 ("Cache", "Library/Application Support/Claude/Cache", 80 * MB)]
        for c in claude {
            add(c.0, "\(home)/\(c.1)", c.2, 0, claudeOpen, claudeHint, safety: .keep, reason: claudeOpen, owner: "com.anthropic.claudefordesktop")
        }
        let cursorOpen = L("Cursor is open")
        for c in [("CachedData", 640 * MB), ("Cache", 330 * MB), ("logs", 160 * MB), ("GPUCache", 70 * MB)] as [(String, Int64)] {
            add(c.0, "\(home)/Library/Application Support/Cursor/\(c.0)", c.1, 0, cursorOpen, cursorHint, safety: .keep,
                reason: cursorOpen, owner: "com.todesktop.230313mzl4w4u92")
        }
        return CategoryScan(category: cat, items: items,
                            summary: L("npm cache, 41 npx packages for MCP servers and CLIs, 5 old Playwright builds. Claude and Cursor caches kept while the apps are open."),
                            details: details, folderHints: hints)
    }

    // Screen 9
    func sessions() -> CategoryScan {
        let cat = Category.sessions
        var items: [CleanItem] = []
        var details: [String: String] = [:]
        let words = ["canvas", "funnel", "offer", "widget", "billing", "preview", "checkout", "storefront", "sync", "report",
                     "auth", "menu", "pricing", "onboarding", "upsell", "theme", "cart", "search", "analytics", "export"]
        let suffix = ["review", "fix", "design", "refactor", "check", "modal", "polish", "spike"]
        func name(_ i: Int) -> String { "\(words[i % words.count])-\(suffix[(i / 3) % suffix.count])-\(hex(i * 37).prefix(6))" }

        func addRepo(_ r: String, safe: Int, safeBytes: Int64, keep: Int, keepBytes: Int64, firsts: [(String, Int64)] = [], seed: Int) {
            let rest = spread(safeBytes - firsts.reduce(0) { $0 + $1.1 }, safe - firsts.count, seed: seed)
            var list = firsts
            for i in 0..<(safe - firsts.count) { list.append((name(seed * 100 + i), rest[i])) }
            for (i, s) in list.enumerated() {
                let cwd = "\(repo(r))/.claude/worktrees/\(s.0)"
                let path = "\(home)/.claude/projects/" + cwd.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
                items.append(CleanItem(id: path, category: cat, title: s.0, path: path, repoPath: repo(r), safety: .safe,
                                       reason: L("Worktree deleted") + " · " + cwd, bytes: s.1,
                                       lastUsed: daysAgo(Double(8 + (i * 3) % 60)), action: .trash([path]),
                                       tag: L("Deleted")))
            }
            let ks = spread(keepBytes, keep, seed: seed + 50)
            for i in 0..<keep {
                let n = i == 0 ? r : name(seed * 100 + 60 + i)
                let cwd = i == 0 ? repo(r) : "\(repo(r))/.claude/worktrees/\(n)"
                let path = "\(home)/.claude/projects/" + cwd.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
                items.append(CleanItem(id: path, category: cat, title: n, path: path, repoPath: repo(r), safety: .keep,
                                       reason: L("Folder still exists"), bytes: ks[i],
                                       lastUsed: daysAgo(Double(i % 6)), action: nil))
                details[path] = Fmt.abbreviate(cwd, home: Self.sources) + " · " + L("folder still exists")
            }
        }
        addRepo("funnel-app", safe: 126, safeBytes: 1_900 * MB, keep: 29, keepBytes: 2_100 * MB,
                firsts: [("canvas-v2-max-modal-f5479d", 325 * MB), ("funnel-canvas-review-9d4491", 204 * MB),
                         ("offer-widget-design-review-99e51c", 145 * MB)], seed: 1)
        addRepo("demo-app", safe: 29, safeBytes: 800 * MB, keep: 20, keepBytes: 1_100 * MB, seed: 2)
        addRepo("acme-cdp", safe: 23, safeBytes: 700 * MB, keep: 9, keepBytes: 1_000 * MB, seed: 3)
        let others = ["pixel-lab", "notes-brain", "coffee-shop", "flowkit", "builder-app", "docs-platform", "ai-toolkit"]
        let counts = [12, 9, 8, 7, 6, 5, 4]
        let otherBytes = spread(900 * MB, others.count, seed: 9)
        for (i, r) in others.enumerated() {
            addRepo(r, safe: counts[i], safeBytes: otherBytes[i], keep: 0, keepBytes: 0, seed: 10 + i)
        }
        let cursorOpen = L("Cursor is open")
        let cs = spread(13 * MB, 44, seed: 99)
        for i in 0..<44 {
            let path = "\(home)/Library/Application Support/Cursor/User/workspaceStorage/\(hex(i * 11))\(hex(i * 5 + 3))"
            items.append(CleanItem(id: path, category: cat, title: "workspace \(hex(i * 11))", path: path, repoPath: nil,
                                   safety: .keep, reason: cursorOpen, bytes: cs[i], lastUsed: daysAgo(Double(30 + i)),
                                   action: nil, ownerBundleIDs: ["com.todesktop.230313mzl4w4u92"]))
            details[path] = L("Folder deleted · Cursor is open")
        }
        return CategoryScan(category: cat, items: items, repos: Self.repos,
                            summary: L("229 Claude Code transcripts of deleted worktrees, 4.3 GB, mostly in funnel-app."),
                            details: details,
                            noRepoTitle: "Cursor",
                            noRepoSubtitle: "~/Library/Application Support/Cursor/User/workspaceStorage · "
                                + L("44 workspaces of deleted folders"))
    }

    // Screen 11
    func build() -> CategoryScan {
        let cat = Category.build
        let dd = "\(home)/Library/Developer/Xcode/DerivedData"
        var items: [CleanItem] = []
        var details: [String: String] = [:]
        let inUse = L("In use")
        func add(_ title: String, _ dir: String, _ repoName: String?, _ bytes: Int64, _ safety: Safety, _ last: Double?, _ detail: String) {
            let path = "\(dd)/\(dir)"
            items.append(CleanItem(id: path, category: cat, title: title, path: path, repoPath: repoName.map(repo), safety: safety,
                                   reason: safety == .keep ? inUse : detail, bytes: bytes, lastUsed: last.map(daysAgo),
                                   action: safety == .keep ? nil : .delete([path]), ownerBundleIDs: ["com.apple.dt.Xcode"]))
            details[path] = detail
        }
        add("DemoBudget", "DemoBudget-bqzkxlrmhwtdfa", "demo-app", 1_300 * MB, .keep, 0,
            L("Workspace in worktree lucid-lewin-ea103d"))
        add("AgentSweeper", "AgentSweeper-cnhgfxuvzpqoib", "agent-sweeper", 13 * MB, .keep, 0, "AgentSweeper.xcodeproj")
        add("SDKExplicitPrecompiledModules", "SDKExplicitPrecompiledModules", nil, 441 * MB, .safe, nil,
            L("Precompiled SDK modules"))
        add("ModuleCache.noindex", "ModuleCache.noindex", nil, 115 * MB, .safe, nil, L("Shared module cache"))
        add("SDKStatCaches.noindex", "SDKStatCaches.noindex", nil, 16 * MB, .safe, nil, L("SDK cache"))
        return CategoryScan(category: cat, items: items, repos: Self.repos,
                            summary: L("0.6 GB of shared Xcode cache. demo-app DerivedData is in use."),
                            details: details,
                            noRepoTitle: L("Shared by Xcode"),
                            noRepoSubtitle: "~/Library/Developer/Xcode/DerivedData · " + L("not part of any project"))
    }

    // Screen 8
    func worktrees() -> CategoryScan {
        let cat = Category.worktrees
        var items: [CleanItem] = []
        var details: [String: String] = [:]
        func add(_ r: String, _ name: String, _ branch: String, _ reason: String, _ idle: Double) {
            let path = "\(repo(r))/.claude/worktrees/\(name)"
            items.append(CleanItem(id: path, category: cat, title: name, path: path, repoPath: repo(r), safety: .keep,
                                   reason: reason, bytes: Int64((name.count * 37) % 900 + 40) * 1_000_000,
                                   lastUsed: daysAgo(idle), action: nil))
            details[path] = branch
        }
        add("funnel-app", "app-store-review-1c830e", "claude/billing-review-lows", L("12 modified files"), 17)
        add("funnel-app", "storefront-artboard-check", "claude/storefront-artboard-check", L("21 untracked files"), 22)
        add("funnel-app", "widget-artboard-check", "claude/widget-artboard-check", L("21 untracked files"), 22)
        add("funnel-app", "wonderful-perlman-4781f2", "fix/preview-menu-collections", L("8 modified, 3 untracked"), 9)
        add("funnel-app", "upsell-copy-tweak-3e1a90", "claude/upsell-copy-tweak", L("4 untracked files"), 12)
        add("funnel-app", "theme-tokens-audit-a07b55", "claude/theme-tokens-audit", L("2 untracked files"), 15)
        add("demo-app", "lucid-lewin-ea103d", "claude/budget-widget", L("1 unpushed commit"), 8)
        add("demo-app", "iphone-duo", "feature/iphone-duo", L("Not merged"), 11)
        add("acme-cdp", "cdp-segment-export-5d2c11", "claude/segment-export", L("5 modified files"), 10)
        add("acme-cdp", "ingest-retry-b8e0f4", "fix/ingest-retry", L("Locked"), 26)
        return CategoryScan(category: cat, items: items, repos: Self.repos,
                            summary: L("Nothing to clean. 10 still have uncommitted changes."),
                            details: details)
    }

    // Screen 12
    func agentData() -> CategoryScan {
        let cat = Category.agentData
        var items: [CleanItem] = []
        var details: [String: String] = [:]
        var hints: [String: FolderHint] = [:]
        func add(_ dir: String, _ bytes: Int64, _ days: Double, _ detail: String, safety: Safety = .review, repoName: String? = nil) {
            let path = "\(home)/\(dir)"
            items.append(CleanItem(id: path, category: cat, title: "~/\(dir)", path: path, repoPath: repoName.map(repo), safety: safety,
                                   reason: safety == .keep ? L("In use") : detail, bytes: bytes, lastUsed: daysAgo(days),
                                   action: safety == .keep ? nil : .trash([path])))
            details[path] = detail
        }
        add(".codeium", 1_200 * MB, 730, L("Codeium data · unused for 2 years"))
        add(".windsurf", 400 * MB, 700, L("Windsurf data · unused for 2 years"))
        add(".agent-browser", 699 * MB, 92, L("Default profile"))
        add(".agent-browser-pixel-lab", 70 * MB, 95, L("Profile of repo pixel-lab · github.com/acme/pixel-lab"), repoName: "pixel-lab")
        add(".agent-browser-storefront", 21 * MB, 96, L("Profile of repo acme-cdp · github.com/acme/storefront"), repoName: "acme-cdp")
        add(".ollama", 110 * MB, 210, L("Unused for 7 months"))
        let empties = [".kiro", ".trae", ".qwen", ".roo", ".continue", ".factory", ".kilocode", ".openhands", ".supermaven", ".zencoder",
                       ".junie", ".iflow", ".qoder", ".codebuddy", ".commandcode", ".kode", ".neovate", ".pochi", ".vibe", ".mux"]
        let emptyPath = "\(home)/.kiro"
        items.append(CleanItem(id: "agent-empty-dirs", category: cat, title: L("20 empty agent folders"),
                               path: emptyPath, repoPath: nil, safety: .review, reason: L("Almost empty (< 64 KB)"),
                               bytes: 0, lastUsed: daysAgo(120), action: .trash(empties.map { "\(home)/\($0)" })))
        details["agent-empty-dirs"] = empties.prefix(5).joined(separator: ", ") + L(" and 15 more")
        hints["agent-empty-dirs"] = FolderHint(id: "empty", title: L("Empty agent folders"),
                                               subtitle: ".kiro, .trae, .qwen, .roo, .continue " + L("and 15 more folders"))
        add(".hermes", 4_000 * MB, 1, L("Used yesterday"), safety: .keep)
        hints["\(home)/.codeium"] = FolderHint(id: "codeium", title: "Codeium / Windsurf", subtitle: "~/.codeium · ~/.windsurf · " + L("unused for 2 years"))
        hints["\(home)/.windsurf"] = hints["\(home)/.codeium"]
        for d in [".agent-browser", ".agent-browser-pixel-lab", ".agent-browser-storefront"] {
            hints["\(home)/\(d)"] = FolderHint(id: "agent-browser", title: "agent-browser",
                                               subtitle: "~/.agent-browser* · " + L("browser profiles, may still hold sign-ins"))
        }
        hints["\(home)/.ollama"] = FolderHint(id: "ollama", title: "Ollama", subtitle: "~/.ollama · " + L("unused for 7 months"))
        hints["\(home)/.hermes"] = FolderHint(id: "hermes", title: "Hermes", subtitle: "~/.hermes · " + L("used yesterday"))
        return CategoryScan(category: cat, items: items, repos: Self.repos,
                            summary: L("Codeium unused for 2 years, agent-browser profiles 3 months, Ollama 7 months. Hermes in use."),
                            details: details, folderHints: hints)
    }

    // Screen 19
    func installers() -> CategoryScan {
        let cat = Category.installers
        let folder = "\(home)/Downloads"
        var items: [CleanItem] = []
        func add(_ name: String, _ bytes: Int64, _ days: Double, _ safety: Safety, _ reason: String, kind: UserFileInfo.Kind = .diskImage,
                 app: (String, String, String)? = nil, installed: (String, String)? = nil) {
            let path = "\(folder)/\(name)"
            var info = UserFileInfo(kind: kind, folder: folder, size: bytes, modified: daysAgo(days), lastOpened: daysAgo(days), added: daysAgo(days))
            if let app { info.appName = app.0; info.appBundleID = app.1; info.appVersion = app.2 }
            if let installed { info.installedVersion = installed.0; info.installedPath = installed.1 }
            items.append(CleanItem(id: path, category: cat, title: name, path: path, repoPath: nil, safety: safety, reason: reason,
                                   bytes: bytes, lastUsed: daysAgo(days), action: safety == .keep ? nil : .trash([path]), file: info))
        }
        add("Figma-124.1.dmg", 412 * MB, 23, .safe, L("\("Figma") \("124.3") installed (DMG has \("124.1"))"),
            app: ("Figma", "com.figma.Desktop", "124.1"), installed: ("124.3", "/Applications/Figma.app"))
        add("Figma-123.0.dmg", 405 * MB, 65, .safe, L("\("Figma") \("124.3") installed (DMG has \("123.0"))"),
            app: ("Figma", "com.figma.Desktop", "123.0"), installed: ("124.3", "/Applications/Figma.app"))
        add("Docker.dmg", 1_900 * MB, 16, .review, L("Installed \("Docker") \("4.36.0") is older than the installer (\("4.38.0"))"),
            app: ("Docker", "com.docker.docker", "4.38.0"), installed: ("4.36.0", "/Applications/Docker.app"))
        add("Postman-osx-11.2.dmg", 310 * MB, 40, .review, L("\("Postman") isn't installed"), app: ("Postman", "com.postmanlabs.mac", "11.2"))
        add("zoomusInstallerFull.pkg", 288 * MB, 90, .review, L("Installer package: check what it installs"), kind: .package)
        add("Arc-1.70.dmg", 240 * MB, 0.2, .keep, L("Downloaded less than a day ago"))
        let hints = UserFileGrouping.hints(items, home: home)
        return CategoryScan(category: cat, items: items, summary: L("2 installers of apps you already have. Packages always need review."),
                            folderHints: hints)
    }

    // Screen 20
    func screenshots() -> CategoryScan {
        let cat = Category.screenshots
        let folder = "\(home)/Desktop"
        var items: [CleanItem] = []
        func add(_ name: String, _ bytes: Int64, _ days: Double, opened: Double?, _ safety: Safety, _ reason: String, recording: Bool = false) {
            let path = "\(folder)/\(name)"
            let info = UserFileInfo(kind: recording ? .recording : .screenshot, folder: folder, size: bytes, modified: daysAgo(days),
                                    lastOpened: opened.map(daysAgo), added: nil, captured: daysAgo(days))
            items.append(CleanItem(id: path, category: cat, title: name, path: path, repoPath: nil, safety: safety, reason: reason,
                                   bytes: bytes, lastUsed: opened.map(daysAgo), action: safety == .keep ? nil : .trash([path]), file: info))
        }
        add("Screenshot 2026-11-03 at 10.22.31.png", 2_100_000, 45, opened: nil, .safe, L("Taken \(45) days ago, not opened since"))
        add("Screenshot 2026-11-02 at 16.05.12.png", 1_800_000, 46, opened: nil, .safe, L("Taken \(46) days ago, not opened since"))
        add("Screen Recording 2026-11-01 at 09.41.07.mov", 486 * MB, 47, opened: nil, .safe, L("Taken \(47) days ago, not opened since"), recording: true)
        add("Screenshot 2026-11-01 at 09.12.44.png", 1_200_000, 47, opened: 30, .review, L("Last opened \(30) days ago"))
        add("Screenshot 2026-10-12 at 14.40.03.png", 1_500_000, 67, opened: nil, .safe, L("Taken \(67) days ago, not opened since"))
        add("Screenshot 2026-09-20 at 08.01.55.png", 900_000, 89, opened: 3, .keep, L("Opened recently"))
        let hints = UserFileGrouping.hints(items, home: home)
        return CategoryScan(category: cat, items: items, summary: L("Old screenshots you never opened again."), folderHints: hints)
    }
}
