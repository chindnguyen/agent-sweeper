import Foundation

// MARK: - The Running pages (SPEC §15.4)
//
// What agents left running, on four pages: sessions and their tasks, MCP servers, dev servers and
// Docker stacks. Rows come from `RunningScanner` (one snapshot, read-only); every stop goes through
// the Executor after the confirmation sheet, never automatically.

/// One page of the sidebar group "Free up RAM & energy".
enum RunningPage: String, CaseIterable, Identifiable, Hashable {
    case sessions, mcp, dev, docker
    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: return L("Sessions & tasks")
        case .mcp: return L("MCP servers")
        case .dev: return L("Dev servers")
        case .docker: return "Docker"
        }
    }

    /// Header subtitle, before the counts.
    var subtitle: String {
        switch self {
        case .sessions: return L("Agent sessions and the commands they started")
        case .mcp: return L("Tool servers agents started")
        case .dev: return L("Servers agents left listening on a port")
        case .docker: return L("Compose and Supabase stacks tied to your projects")
        }
    }

    var icon: String {
        switch self {
        case .sessions: return "waveform.path.ecg"
        case .mcp: return "server.rack"
        case .dev: return "globe"
        case .docker: return "shippingbox"
        }
    }

    /// Whether `item` is listed on this page. Sleep blockers belong to the Overview card (SPEC §15.4).
    func contains(_ item: CleanItem) -> Bool {
        if item.docker != nil { return self == .docker }
        guard let g = item.process?.group else { return false }
        switch self {
        case .sessions: return g == .session || g == .task
        case .mcp: return g == .mcpServer
        case .dev: return g == .devServer
        case .docker: return false
        }
    }

    /// Docker stacks have no session: they group by repo.
    var groupOptions: [RunningGroupBy] { self == .docker ? [.repo, .none] : RunningGroupBy.allCases }
}

/// "Group by" on a Running page.
enum RunningGroupBy: String, CaseIterable, Identifiable, Hashable {
    case session, repo, none
    var id: String { rawValue }

    var title: String {
        switch self {
        case .session: return L("Session")
        case .repo: return L("Repo")
        case .none: return L("No grouping")
        }
    }
}

/// Per-page UI state, like `PageState` for the disk categories.
struct RunningPageState: Equatable {
    var filter: ItemFilter
    var groupBy: RunningGroupBy
    var selection = Selection()
    /// User overrides of the default (the first 3 groups and the "No grouping" list open, others collapsed).
    var collapsed: [String: Bool] = [:]

    init(page: RunningPage, items: [CleanItem]) {
        filter = ItemFilter.defaultFor(items)
        groupBy = page == .docker ? .repo : .session
    }

    /// The first `openByDefault` groups start open, the rest collapsed, and so do kept-only context
    /// groups; the single group of "No grouping" always starts open (DESIGN §4). A group's start state is
    /// fixed the first time it shows (`seedDefaults`), so re-sorting (the Running pages' refresh, a
    /// filter change) never opens or closes a group by itself; what the user opens or closes is kept.
    func isCollapsed(_ g: DisplayGroup, at index: Int) -> Bool {
        collapsed[g.id] ?? PageState.startsCollapsed(g, at: index)
    }

    /// Records the start state of groups seen for the first time; false when nothing was new.
    mutating func seedDefaults(_ groups: [DisplayGroup]) -> Bool {
        var changed = false
        for (i, g) in groups.enumerated() where collapsed[g.id] == nil {
            collapsed[g.id] = PageState.startsCollapsed(g, at: i)
            changed = true
        }
        return changed
    }

    /// True when every group shown is open (the toolbar then offers "Collapse all").
    func allExpanded(_ groups: [DisplayGroup]) -> Bool {
        groups.enumerated().allSatisfy { !isCollapsed($0.element, at: $0.offset) }
    }

    /// Expand all / Collapse all for the groups shown.
    mutating func setCollapsed(_ groups: [DisplayGroup], _ value: Bool) {
        for g in groups { collapsed[g.id] = value }
    }
}

/// The last read of what runs: process rows (and Docker stacks when Docker was read).
struct RunningState: Equatable {
    var items: [CleanItem]
    /// Why the list may be incomplete ("Docker did not answer").
    var problem: String?
    /// nil while Docker has not been read in this session (it is read only on the Docker page).
    var docker: DockerState?
    var at: Date
    /// When Docker was last read (its stacks are carried over between reads that skip it).
    var dockerAt: Date? = nil
    /// Groups of processes holding a large part of the Mac's memory (SPEC §15.5a); nil when the processes
    /// could not be read.
    var heavy: [HeavyMemory]? = []

    static func == (a: RunningState, b: RunningState) -> Bool {
        a.items.map(\.id) == b.items.map(\.id) && a.items.map(\.safety) == b.items.map(\.safety)
            && a.items.map(\.bytes) == b.items.map(\.bytes) && a.problem == b.problem && a.docker == b.docker && a.at == b.at
            && a.dockerAt == b.dockerAt && a.heavy == b.heavy
    }

    /// The rows of a page. On the MCP page the copies of one server that sessions keep are one row
    /// (per repo when grouped by repo).
    func items(on page: RunningPage, groupBy: RunningGroupBy = .session) -> [CleanItem] {
        let rows = items.filter(page.contains)
        guard page == .mcp else { return rows }
        // People know a server by the name they gave it in the config; the process goes on the second line.
        return MCPCopies.merged(rows, byRepo: groupBy == .repo).map { row in
            guard let name = row.process?.configName else { return row }
            var row = row
            row.title = name
            return row
        }
    }

    /// RAM held by `safe` and `review` rows: the sidebar figure (sessions already hold their children).
    var reclaimableBytes: Int64 {
        let sessions = Set(items.compactMap { $0.process?.group == .session && $0.safety != .keep ? $0.process?.id : nil })
        return items.reduce(Int64(0)) { sum, i in
            guard i.safety != .keep, let p = i.process, p.group != .sleepBlocker else { return sum }
            if let s = p.sessionID, sessions.contains(s) { return sum }
            return sum + p.rssBytes
        }
    }

    /// RAM held by `rows`, whatever their safety, each process counted once (a listed session's RSS
    /// already holds the rows it started). Sleep blockers and Docker stacks have none.
    static func heldBytes(_ rows: [CleanItem]) -> Int64 {
        let sessions = Set(rows.compactMap { $0.process?.group == .session ? $0.process?.id : nil })
        return rows.reduce(Int64(0)) { sum, i in
            guard let p = i.process, p.group != .sleepBlocker else { return sum }
            if let s = p.sessionID, sessions.contains(s) { return sum }
            return sum + p.rssBytes
        }
    }

    /// Number of processes behind the listed rows, each counted once.
    var processCount: Int {
        let sessions = Set(items.compactMap { $0.process?.group == .session ? $0.process?.id : nil })
        return items.reduce(0) { n, i in
            guard let p = i.process, p.group != .sleepBlocker else { return n }
            if let s = p.sessionID, sessions.contains(s) { return n }
            return n + max(1, p.processCount)
        }
    }

    var dockerStacks: Int { items.filter { $0.docker != nil }.count }
}

// MARK: - Copies of one MCP server (SPEC §15.2 c)

/// A server declared for every project runs once per session. Those copies say the same thing and none
/// can be stopped here, so they show as one row with their number and memory. Copies left with no agent
/// keep their own rows (each can be stopped), and copies an app holds are already one row.
enum MCPCopies {
    static func merged(_ rows: [CleanItem], byRepo: Bool) -> [CleanItem] {
        func key(_ i: CleanItem) -> String? {
            guard let p = i.process, p.group == .mcpServer, i.safety == .keep, i.action == nil, p.sessionID != nil,
                  let k = p.groupKey, let agent = p.agent else { return nil }
            return [agent, k, byRepo ? i.repoPath ?? "" : ""].joined(separator: "\u{0}")
        }
        let members = Dictionary(grouping: rows.filter { key($0) != nil }, by: { key($0)! })
        var done = Set<String>()
        return rows.compactMap { i in
            guard let k = key(i), let copies = members[k], copies.count > 1 else { return i }
            return done.insert(k).inserted ? merge(copies, key: k) : nil
        }
    }

    private static func merge(_ copies: [CleanItem], key: String) -> CleanItem {
        var item = copies[0]
        let all = copies.compactMap(\.process)
        guard var p = item.process else { return item }
        func unique<T: Hashable>(_ values: [T]) -> [T] { var seen = Set<T>(); return values.filter { seen.insert($0).inserted } }
        let sessions = Set(all.compactMap(\.sessionID)).count
        p.id = "mcp:" + key
        p.rssBytes = all.reduce(0) { $0 + $1.rssBytes }
        p.cpuTime = all.reduce(0) { $0 + $1.cpuTime }
        p.processCount = all.reduce(0) { $0 + $1.processCount }
        p.cpuLastHour = all.contains { $0.cpuLastHour == nil } ? nil : all.reduce(0) { $0 + ($1.cpuLastHour ?? 0) }
        p.ports = Set(all.flatMap(\.ports)).sorted()
        p.copies = all.count
        p.mergedRows = all.count
        p.reach = nil
        p.sessionPlaces = unique(all.compactMap(\.sessionPlace))
        p.sessionPlace = nil
        p.sessionHolders = unique(all.flatMap { $0.sessionHolders ?? [] })
        let sources = all.compactMap(\.mcpSources)
        p.mcpSources = sources.isEmpty ? nil : unique(sources.flatMap { $0 })
        p.someUndeclared = sources.contains { $0.isEmpty } && sources.contains { !$0.isEmpty }
        if sessions > 1 {
            let follows = all.allSatisfy { $0.reason == .followsSession }
            p.reason = follows ? .followsSessions(count: sessions) : .usedByLiveSessions(count: sessions)
        }
        item.id = "process:" + p.id
        item.reason = p.reason.text
        item.bytes = p.rssBytes
        if Set(copies.map(\.repoPath)).count > 1 { item.repoPath = nil }
        if Set(copies.map(\.path)).count > 1 { item.path = ""; p.cwd = nil }
        item.process = p
        return item
    }
}

/// Where a running MCP server comes from and how to get rid of it. The app only says it: it never edits
/// a config file.
struct MCPOrigin: Equatable {
    var text: String
    var advice: String
    /// Files to show in Finder.
    var paths: [String] = []
    /// Terminal command that removes the entry Claude Code has for every project.
    var command: String? = nil

    static let maxPlaces = 3

    /// nil for a server left with no agent (it can just be stopped), or when nothing useful is known.
    static func of(_ p: RunningItem, home: String) -> MCPOrigin? {
        guard p.group == .mcpServer, p.agent != nil, let sources = p.mcpSources else { return nil }
        guard !sources.isEmpty else {
            guard (p.mergedRows ?? 1) > 1 else { return nil }
            return MCPOrigin(text: L("Not found in the config files Agent Sweeper could read: it may come from somewhere else, or was removed since."),
                             advice: L("If you removed it:") + " " + restart(p))
        }
        var names: [String] = [], places: [String] = [], paths: [String] = []
        for s in sources {
            let name = "“\(s.name)”", place = place(s, home: home)
            if !names.contains(name) { names.append(name) }
            if !places.contains(place) { places.append(place) }
            if !paths.contains(s.path) { paths.append(s.path) }
        }
        let more = places.count - maxPlaces
        let shown = places.prefix(maxPlaces).joined(separator: ", ") + (more > 0 ? ", " + L("\(String(more)) more") : "")
        let text = L("Declared as \(names.joined(separator: ", ")) in \(shown).")
            + (p.someUndeclared == true ? " " + L("Some copies match no config found: they may come from somewhere else.") : "")
        let removable = sources.filter { $0.scope != .managed }
        guard !removable.isEmpty else {
            return MCPOrigin(text: text, advice: L("Your organization set it: only your administrator can remove it."), paths: paths)
        }
        let onlyPlugins = removable.allSatisfy { if case .plugin = $0.scope { return true } else { return false } }
        let remove = places.count > 1 ? L("Not using it? Remove it from each of them.")
            : (onlyPlugins ? L("Not using it? Turn that plugin off or uninstall it.") : L("Not using it? Remove it there."))
        // Entries of several names may be servers that differ only by `env`, which is never read: no command
        // then, so that none is removed by mistake.
        let user = sources.first { $0.scope == .user }?.name
        let command = Set(sources.map(\.name)).count == 1 ? user.flatMap { isPlainName($0) ? "claude mcp remove \($0) --scope user" : nil } : nil
        return MCPOrigin(text: text, advice: remove + " " + restart(p), paths: paths,
                         command: command)
    }

    /// Names `claude mcp` takes; any other is never put in a command to paste.
    static func isPlainName(_ name: String) -> Bool {
        name.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_-]*\z"#, options: .regularExpression) != nil
    }

    private static func place(_ s: MCPSource, home: String) -> String {
        let file = Fmt.abbreviate(s.path, home: home)
        switch s.scope {
        case .user: return L("\(file) (every project)")
        case .local(let folder): return L("\(file) (only \((folder as NSString).lastPathComponent))")
        case .desktop: return (s.path as NSString).lastPathComponent + " (Claude Desktop)"
        case .plugin(let name): return L("the plugin \(name)")
        case .project, .managed: return file
        }
    }

    private static func restart(_ p: RunningItem) -> String {
        let holders = p.sessionHolders ?? [p.agent ?? ""]
        let apps = holders.filter { !$0.isEmpty }.joined(separator: ", ")
        if apps.isEmpty { return L("Copies already running stay until their sessions end: close and start those again.") }
        if holders.contains("") {
            return L("Copies already running stay until you quit and reopen \(apps) and restart the sessions in a terminal. That interrupts tasks in progress.")
        }
        return L("Copies already running stay until you quit and reopen \(apps). That interrupts tasks in progress.")
    }
}

// MARK: - Groups

enum RunningGrouping {
    /// The group cards of a page: by agent session (rows a session started sit under it; rows of an
    /// agent app with no session under the app; orphans together), by repo, or one flat group.
    /// Groups with no row under the filter are dropped, except kept-only groups under Safe / To
    /// review, which stay at the end, starting collapsed, as context (as on the disk pages); only
    /// next to groups that match: alone they read as rows of that filter that cannot be selected.
    static func groups(_ items: [CleanItem], page: RunningPage, filter: ItemFilter, groupBy: RunningGroupBy,
                       home: String) -> [DisplayGroup] {
        let buckets = bucket(items, page: page, groupBy: groupBy, home: home)
        var main: [DisplayGroup] = []
        var context: [DisplayGroup] = []
        for var g in buckets {
            g.rows = sorted(g.allItems.filter(filter.matches))
            if !g.rows.isEmpty {
                main.append(g)
            } else if filter == .safe || filter == .review, g.allItems.allSatisfy({ $0.safety == .keep }) {
                g.rows = sorted(g.allItems)
                g.isContext = true
                context.append(g)
            }
        }
        return main.isEmpty ? [] : main + context
    }

    /// A session first, then its rows by RAM.
    static func sorted(_ rows: [CleanItem]) -> [CleanItem] {
        rows.sorted { a, b in
            let sa = a.process?.group == .session, sb = b.process?.group == .session
            if sa != sb { return sa }
            return (a.bytes ?? 0) > (b.bytes ?? 0)
        }
    }

    static let orphanID = "orphan"

    private static func bucket(_ items: [CleanItem], page: RunningPage, groupBy: RunningGroupBy, home: String) -> [DisplayGroup] {
        guard !items.isEmpty else { return [] }
        var order: [String] = []
        var members: [String: [CleanItem]] = [:]
        func add(_ key: String, _ item: CleanItem) {
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(item)
        }
        switch groupBy {
        case .none:
            return [DisplayGroup(id: "all", kind: .flat, title: page.title, repo: nil, subtitle: nil,
                                 rows: [], allItems: items, isContext: false)]
        case .repo:
            for i in items { add(i.repoPath.map { "repo:" + $0 } ?? "none", i) }
        case .session:
            for i in items { add(sessionKey(i, in: items), i) }
        }
        let groups = order.map { key in
            group(key, members[key] ?? [], all: items, home: home)
        }
        // Groups that hold something to stop first, then by RAM; orphans and "no repo" last.
        return groups.sorted { a, b in
            let la = a.id == orphanID || a.id == "none", lb = b.id == orphanID || b.id == "none"
            if la != lb { return lb }
            let sa = a.allItems.contains(where: \.isSelectable), sb = b.allItems.contains(where: \.isSelectable)
            if sa != sb { return sa }
            return RunningState.heldBytes(a.allItems) > RunningState.heldBytes(b.allItems)
        }
    }

    /// "session:<id>" for a session and the rows it started (when that session is listed);
    /// "agent:<name>" for rows an agent app holds without a listed session; "orphan" otherwise.
    static func sessionKey(_ item: CleanItem, in items: [CleanItem]) -> String {
        guard let p = item.process else {
            return item.repoPath.map { "repo:" + $0 } ?? orphanID   // a Docker stack
        }
        if p.group == .session { return "session:" + p.id }
        if let s = p.sessionID, items.contains(where: { $0.process?.id == s }) { return "session:" + s }
        if let a = p.heldBy ?? p.agent { return "agent:" + a }
        return orphanID
    }

    private static func group(_ key: String, _ rows: [CleanItem], all: [CleanItem], home: String) -> DisplayGroup {
        var title: String
        var subtitle: String?
        var kind: DisplayGroup.Kind = .folder
        if key.hasPrefix("session:") {
            let session = rows.first { $0.process?.group == .session }?.process
            let dir = session?.cwd ?? rows.first?.path ?? ""
            let repo = rows.first?.repoPath
            title = ((repo ?? dir) as NSString).lastPathComponent
            if title.isEmpty { title = session?.title ?? L("Session") }
            var parts: [String] = []
            if !dir.isEmpty { parts.append(Fmt.abbreviate(dir, home: home)) }
            if let s = session {
                parts.append(s.heldBy ?? s.agent ?? s.title)
                if s.processCount > 1 { parts.append(RunningCopy.children(s.processCount - 1)) }
            }
            subtitle = parts.joined(separator: " · ")
            kind = .repo
        } else if key.hasPrefix("agent:") {
            let agent = String(key.dropFirst("agent:".count))
            title = agent
            // Rows of sessions listed on another page (MCP servers of a session) say where they are.
            subtitle = rows.allSatisfy({ $0.process?.sessionID != nil })
                ? L("Started by \(agent) sessions, listed on Sessions & tasks")
                : L("Started by \(agent), not tied to a session listed here")
        } else if key.hasPrefix("repo:") {
            let path = String(key.dropFirst("repo:".count))
            title = (path as NSString).lastPathComponent
            subtitle = Fmt.abbreviate(path, home: home)
            kind = .repo
        } else if key == "none" {
            title = L("No repo")
            subtitle = nil
            kind = .noRepo
        } else {
            title = L("Left running with no agent")
            subtitle = L("Their agent session has ended")
            kind = .noRepo
        }
        return DisplayGroup(id: key, kind: kind, title: title, repo: nil, subtitle: subtitle,
                            rows: [], allItems: rows, isContext: false)
    }
}

// MARK: - Copy

enum RunningCopy {
    /// The tag next to a session group's title, short and lowercase: "active 2h ago", "started 5m ago".
    /// Only when the group's tag would be that time (every row kept for it); nil otherwise.
    static func groupTime(_ group: DisplayGroup) -> String? {
        guard group.status != nil, let reason = group.allItems.first?.process?.reason else { return nil }
        switch reason {
        case .activeRecently(let ago): return L("active \(compact(ago)) ago")
        case .startedRecently(let age): return L("started \(compact(age)) ago")
        default: return nil
        }
    }

    /// "2m", "3h", "2d" (at least "1m", like the row's own time).
    static func compact(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 3600 { return L("\(String(max(1, Int(s / 60))))m") }
        if s < 48 * 3600 { return L("\(String(Int(s / 3600)))h") }
        return L("\(String(Int(s / 86_400)))d")
    }

    static func children(_ n: Int) -> String {
        n == 1 ? L("1 child process") : L("\(n) child processes")
    }

    static func processes(_ n: Int) -> String {
        n == 1 ? L("1 process") : L("\(n) processes")
    }

    static func stacks(_ n: Int) -> String {
        n == 1 ? L("1 stack") : L("\(n) stacks")
    }

    /// The tag after a row's name: "Session", "Task", "MCP", "Dev server", "Docker".
    static func kind(_ item: CleanItem) -> String {
        if item.docker != nil { return "Docker" }
        switch item.process?.group {
        case .session?: return L("Session")
        case .task?: return L("Task")
        case .mcpServer?: return "MCP"
        case .devServer?: return L("Dev server")
        case .sleepBlocker?: return L("Keeps awake")
        case nil: return ""
        }
    }

    /// The row's second line: the reason, then what helps decide (copies, ports, the hint).
    static func detail(_ item: CleanItem) -> String {
        var parts = [item.reason]
        if let p = item.process {
            // Named after its config entry: the process comes first here.
            if p.group == .mcpServer, item.title != p.title { parts.insert(p.title, at: 0) }
            if let place = p.sessionPlace, p.group == .mcpServer { parts.append(L("session in \(place)")) }
            if let places = p.sessionPlaces, !places.isEmpty {
                let list = places.prefix(3).joined(separator: ", ") + (places.count > 3 ? ", …" : "")
                parts.append(places.count == 1 ? L("in \(list)", context: "sessions") : L("in \(String(places.count)) folders: \(list)", context: "sessions"))
            }
            // An app's copies already say how many in their reason, and so does a row with one copy per session.
            let counted: Bool
            switch p.reason {
            case .extraCopies: counted = true
            case .usedByLiveSessions(let n), .followsSessions(let n): counted = n == p.copies
            default: counted = false
            }
            if p.copies > 1, p.group == .mcpServer, !counted { parts.append(L("\(p.copies) copies")) }
            if !p.ports.isEmpty, p.group != .devServer {
                parts.append(p.ports.count == 1 ? L("port \(String(p.ports[0]))") : L("ports \(p.ports.map(String.init).joined(separator: ", "))"))
            }
            if let h = p.hint { parts.append(h) }
        } else if let d = item.docker {
            parts.append(d.containerNames.prefix(4).joined(separator: ", ") + (d.containerNames.count > 4 ? ", …" : ""))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The safety badge of a row: "With session" for a row that stops with its session.
    static func badge(_ item: CleanItem) -> String? {
        switch item.process?.reason {
        case .followsSession?, .followsSessions?: return L("With session")
        default: return nil
        }
    }

    /// CPU time ("0 s", "12 s", "4 min", "2.5 h"); "—" when unknown.
    static func cpu(_ seconds: TimeInterval?) -> String {
        guard let s = seconds else { return "—" }
        if s < 60 { return L("\(String(Int(s.rounded()))) s") }
        if s < 3600 { return L("\(String(Int((s / 60).rounded()))) min") }
        let h = s / 3600
        return L("\(h < 10 ? L10n.decimal(h, L10n.current) : String(Int(h.rounded()))) h")
    }

    /// Header subtitle: "Agent sessions and … · 23 processes · 2.9 GB RAM" (when it was read sits
    /// next to Refresh, `updated`).
    static func subtitle(_ page: RunningPage, state: RunningState?, now: Date) -> String {
        guard let state else { return page.subtitle }
        let items = state.items(on: page)
        var parts = [page.subtitle]
        if page == .docker {
            switch state.docker {
            case .running?: parts.append(stacks(items.count))
            case .notRunning?: parts.append(L("Docker is not running"))
            case .noAnswer?: parts.append(L("Docker did not answer"))
            case nil: break
            }
        } else {
            let scoped = RunningState(items: items, problem: nil, docker: nil, at: state.at)
            parts.append(processes(scoped.processCount))
            parts.append(L("\(Fmt.bytes(RunningState.heldBytes(items))) RAM"))
        }
        return parts.joined(separator: " · ")
    }

    static func updated(_ at: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(at)))
        if s < 60 { return L("Updated \(s) s ago") }
        return L("Updated \(s / 60) min ago")
    }
}

// MARK: - Stop confirmation (SPEC §15.4, §8)

enum StopAcknowledgement: Hashable {
    /// A session active within the last hour (or whose activity is unknown).
    case sessionMayLoseWork(agent: String)
    /// Force stop (SIGKILL).
    case unsavedWorkLost
}

/// The "Stop N processes?" / "Stop N containers?" / "Force stop N processes?" sheet.
struct StopModel: Equatable {
    let items: [CleanItem]
    /// SIGKILL for processes that did not quit within 10 s.
    let force: Bool
    let required: Set<StopAcknowledgement>
    var acknowledged: Set<StopAcknowledgement> = []

    init(items: [CleanItem], force: Bool = false) {
        // Only rows that offer a stop; a force stop only for processes.
        var ok = items.filter { $0.isSelectable && $0.action?.isRunningAction == true && (!force || $0.process != nil) }
        // A selected row in a selected session's process group stops with it, in the same signal: not
        // separately, and never before it (ending a task first could wake the agent, which the
        // session's re-check would then see as active).
        let groups = ok.compactMap { i -> (id: String, pgid: Int32)? in
            guard let p = i.process, p.group == .session, p.groupScope else { return nil }
            return (p.id, p.pgid)
        }
        ok.removeAll { i in
            guard let p = i.process, p.group != .session, let s = p.sessionID else { return false }
            return groups.contains { $0.id == s && $0.pgid == p.pgid }
        }
        self.items = ok
        self.force = force
        var req = Set<StopAcknowledgement>()
        if force { req.insert(.unsavedWorkLost) }
        for i in ok where Self.mayBeActive(i) { req.insert(.sessionMayLoseWork(agent: i.process?.agent ?? L("the agent"))) }
        required = req
    }

    /// A session that was active within the last hour, or whose activity is unknown.
    static func mayBeActive(_ item: CleanItem) -> Bool {
        guard let p = item.process, p.group == .session else { return false }
        switch p.reason {
        case .activeRecently: return true
        case .startedRecently(let age): return age < 3600
        case .activityUnknown: return true
        case .noActivity(let d, _, _): return d < 3600
        default: return false
        }
    }

    var processes: [CleanItem] { items.filter { $0.process != nil } }
    var stacks: [CleanItem] { items.filter { $0.docker != nil } }
    var containerCount: Int { stacks.reduce(0) { $0 + ($1.docker?.containerIDs.count ?? 0) } }
    var isDocker: Bool { processes.isEmpty && !stacks.isEmpty }

    /// RAM the stopped processes hold, each counted once: a session's group, or the session alone
    /// when it stops with process scope; a selected row inside a selected session's group once.
    var ramBytes: Int64 {
        let groups = Set(processes.compactMap { i -> String? in
            guard let p = i.process, p.group == .session, p.groupScope else { return nil }
            return "\(p.id)|\(p.pgid)"
        })
        return processes.reduce(Int64(0)) { sum, i in
            guard let p = i.process, p.group != .sleepBlocker else { return sum }
            if p.group != .session, let s = p.sessionID, groups.contains("\(s)|\(p.pgid)") { return sum }
            return sum + Self.stoppedBytes(p)
        }
    }

    /// RSS a stop of `p` reaches: for a session its process group (or itself alone), else the row's.
    static func stoppedBytes(_ p: RunningItem) -> Int64 {
        guard p.group == .session, let r = p.reach else { return p.rssBytes }
        return p.groupScope ? r.group.rssBytes : r.own.rssBytes
    }

    var canConfirm: Bool { !items.isEmpty && acknowledged.isSuperset(of: required) }

    func isOn(_ a: StopAcknowledgement) -> Bool { acknowledged.contains(a) }

    mutating func set(_ a: StopAcknowledgement, _ on: Bool) {
        guard required.contains(a) else { return }
        if on { acknowledged.insert(a) } else { acknowledged.remove(a) }
    }

    var title: String {
        if force { return processes.count == 1 ? L("Force stop 1 process?") : L("Force stop \(processes.count) processes?") }
        if isDocker { return containerCount == 1 ? L("Stop 1 container?") : L("Stop \(containerCount) containers?") }
        let n = items.count
        return n == 1 ? L("Stop 1 process?") : L("Stop \(n) processes?")
    }

    var subtitle: String {
        if force { return L("It did not quit within 10 s. A force stop (SIGKILL) ends it at once.") }
        if isDocker { return L("docker stop on these stacks, with Docker's usual grace period.") }
        return L("They get a request to quit (SIGTERM). Anything still running after 10 s is listed so you can decide.")
    }

    var confirmTitle: String {
        if force { return L("Force stop") }
        if isDocker { return containerCount == 1 ? L("Stop 1 container") : L("Stop \(containerCount) containers") }
        let n = items.count
        let base = n == 1 ? L("Stop 1 process") : L("Stop \(n) processes")
        return ramBytes > 0 ? base + " · " + L("≈ \(Fmt.bytes(ramBytes)) RAM") : base
    }

    func ackText(_ a: StopAcknowledgement) -> String {
        switch a {
        case .sessionMayLoseWork(let agent): return L("I understand \(agent) may lose a task in progress")
        case .unsavedWorkLost: return L("I understand unsaved work in this process is lost")
        }
    }

    struct Line: Identifiable, Equatable {
        var id: String
        var text: String
        var mono: String?
        var amount: String
        var indent = false
    }

    /// "What stops": each row, and under a session the child processes that stop with it.
    func lines(all: [CleanItem]) -> [Line] {
        var out: [Line] = []
        for i in items {
            if let d = i.docker {
                out.append(Line(id: i.id, text: d.containerNames.joined(separator: ", "), mono: nil,
                                amount: d.containerIDs.count == 1 ? L("1 container") : L("\(d.containerIDs.count) containers")))
                continue
            }
            guard let p = i.process else { continue }
            out.append(Line(id: i.id, text: [p.cwd.map { ($0 as NSString).lastPathComponent }, i.reason].compactMap { $0 }.joined(separator: " · "),
                            mono: p.title, amount: Fmt.bytes(p.group == .session ? Self.stoppedBytes(p) : i.bytes)))
            guard p.group == .session, p.processCount > 1 else { continue }
            // Only what shares the session's process group gets the signal; the rest is listed apart
            // (SPEC §4 invariant 17). With process scope, only the session process itself.
            let selected = Set(items.map(\.id))
            func names(_ list: [String], total: Int) -> String {
                list.isEmpty ? "" : ": " + list.prefix(3).joined(separator: ", ") + (total > 3 ? ", …" : "")
            }
            let children = Self.groupChildren(of: p, in: all)
            let reachCount = p.groupScope ? (p.reach?.group.count ?? p.processCount) - 1 : 0
            if reachCount > 0 {
                let text = L("\(RunningCopy.children(reachCount)) stop with it") + names(children.compactMap { $0.process?.title }, total: children.count)
                let bytes = (p.reach?.group.rssBytes ?? 0) - (p.reach?.own.rssBytes ?? 0)
                out.append(Line(id: i.id + ":children", text: text, mono: nil, amount: bytes > 0 ? Fmt.bytes(bytes) : "", indent: true))
            }
            // Selected rows outside what the stop reaches have their own line: not "keeps running".
            let alsoSelected = all.filter { selected.contains($0.id) && $0.process?.sessionID == p.id
                && !(p.groupScope && $0.process?.pgid == p.pgid) }.count
            var left = p.groupScope ? (p.reach?.outsideGroup ?? []) : []
            let leftCount = (p.groupScope ? left.count : p.processCount - 1) - alsoSelected
            if alsoSelected > 0 { left = [] }   // names cannot be matched to rows: count only
            if leftCount > 0 {
                let text = (leftCount == 1 ? L("1 child process keeps running") : L("\(String(leftCount)) child processes keep running"))
                    + names(left, total: left.count)
                out.append(Line(id: i.id + ":left", text: text, mono: nil, amount: "", indent: true))
            }
        }
        return out
    }

    /// "Ports freed": the ports the stopped rows (and a session's children) listen on.
    func ports(all: [CleanItem]) -> [Line] {
        var out: [Line] = []
        var seen = Set<Int>()
        for i in processes {
            guard let p = i.process else { continue }
            // A session frees only the ports of what its stop reaches; label each by the listed row
            // that holds it when there is one.
            let labels = Self.groupChildren(of: p, in: all).compactMap(\.process)
            let ports: [Int]
            if p.group == .session, let r = p.reach { ports = p.groupScope ? r.group.ports : r.own.ports } else { ports = p.ports }
            for port in ports where seen.insert(port).inserted {
                let title = labels.first { $0.ports.contains(port) }?.title ?? p.title
                out.append(Line(id: "port:\(port)", text: "\(port) · \(title)", mono: nil, amount: ""))
            }
        }
        return out
    }

    /// Listed rows a session started that sit in its process group, so a group stop reaches them.
    static func groupChildren(of session: RunningItem, in all: [CleanItem]) -> [CleanItem] {
        guard session.groupScope else { return [] }
        return all.filter { $0.process?.sessionID == session.id && $0.process?.pgid == session.pgid && $0.process?.id != session.id }
    }

    var notAffected: String {
        isDocker ? L("Volumes and data are kept; docker start or supabase start brings them back")
            : L("Files on disk, the agent's transcript, other sessions")
    }

    /// What the Executor runs: the scanned actions, or SIGKILL for a force stop.
    var requests: [CleanItem] {
        items.map { i in
            guard force, case .processTerminate(let pid, let start, let scope)? = i.action else { return i }
            var k = i
            k.action = .processKill(pid: pid, start: start, scope: scope)
            return k
        }
    }
}

extension ItemFilter {
    /// Running pages: no "Running" segment.
    static let runningSegments: [ItemFilter] = [.safe, .review, .keep, .all]
}
