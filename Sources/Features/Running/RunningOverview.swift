import Foundation

// MARK: - "Running now" (SPEC §15.4): the Overview card and the menu bar line
//
// A summary of the last read of what runs: what can be stopped (safe and to-review rows), the four
// that weigh most, and the sleep blockers. It only reads; every stop goes through a Running page.

struct RunningOverview: Equatable {
    struct Row: Identifiable, Equatable {
        var id: String
        var title: String
        var detail: String
        /// CPU over the last hour; nil when unknown (Docker, or a process seen only once).
        var cpu: TimeInterval?
        var bytes: Int64?
        var safety: Safety
        var page: RunningPage
        /// How much the row weighs on the Mac; nil when neither its CPU nor its RAM is known.
        var impact: RunningImpact? { RunningImpact.of(cpu: cpu, bytes: bytes) }
    }

    /// RAM held by `safe` and `review` rows, each process counted once.
    var ramBytes: Int64
    /// Processes behind those rows.
    var processes: Int
    /// Docker stacks among them.
    var stacks: Int
    /// CPU those rows used over the last hour; nil when none of them is known yet.
    var cpuLastHour: TimeInterval?
    var bootedSimulators: Int
    /// At most four, by CPU over the last hour, then RAM.
    var rows: [Row]
    /// "Claude has kept the Mac awake for 22 h · Quit Claude to release it".
    var blockers: [String]

    static let maxRows = 4

    /// One figure of the summary row.
    struct Stat: Equatable {
        enum Kind: Equatable { case ram, processes, cpu, stacks, simulators }
        var kind: Kind
        var value: String
        var label: String
    }

    /// The summary row shows only what is there (DESIGN §4): RAM, processes and CPU when processes can
    /// be stopped, the Docker stacks when there are some, booted simulators. With only Docker or only a
    /// sleep blocker the card never shows "0 MB · 0 processes" next to its rows.
    var stats: [Stat] {
        var out: [Stat] = []
        if processes > 0 {
            out.append(Stat(kind: .ram, value: Fmt.bytes(ramBytes), label: L("RAM held by what can be stopped")))
            out.append(Stat(kind: .processes, value: "\(processes)", label: processes == 1 ? L("process") : L("processes")))
            out.append(Stat(kind: .cpu, value: cpuLastHour.map { RunningCopy.cpu($0) } ?? "—", label: L("CPU in the last hour")))
        }
        if stacks > 0 {
            out.append(Stat(kind: .stacks, value: "\(stacks)", label: stacks == 1 ? L("Docker stack") : L("Docker stacks")))
        }
        if bootedSimulators > 0 {
            out.append(Stat(kind: .simulators, value: "\(bootedSimulators)",
                            label: bootedSimulators == 1 ? L("simulator booted") : L("simulators booted")))
        }
        return out
    }

    /// The "Left running" label beside the title: only when processes or Docker stacks can be stopped.
    var showsLeftRunning: Bool { processes > 0 || stacks > 0 }

    /// Something to show: a row to stop or a sleep blocker.
    var isEmpty: Bool { rows.isEmpty && blockers.isEmpty }

    /// Docker is read only on its page: stacks older than this are left out of the card and the
    /// menu line, which show no age (the page does).
    static let dockerFreshness: TimeInterval = 3600

    static func make(_ state: RunningState, bootedSimulators: Int = 0, now: Date = Date()) -> RunningOverview {
        let dockerFresh = state.dockerAt.map { now.timeIntervalSince($0) <= dockerFreshness } ?? false
        let stoppable = state.items.filter {
            $0.safety != .keep && $0.process?.group != .sleepBlocker && ($0.docker == nil || dockerFresh)
        }
        let scoped = RunningState(items: stoppable, problem: nil, docker: nil, at: state.at)
        // Rows a listed session started are inside it: its RSS and CPU already hold them.
        let sessions = Set(stoppable.compactMap { $0.process?.group == .session ? $0.process?.id : nil })
        let top = stoppable.filter { i in
            guard let s = i.process?.sessionID else { return true }
            return !sessions.contains(s)
        }
        let cpus = top.compactMap { $0.process?.cpuLastHour }
        var blockers: [String] = []
        for i in state.items {
            guard let p = i.process, p.group == .sleepBlocker else { continue }
            let text = [i.reason, p.hint].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !blockers.contains(text) { blockers.append(text) }   // two helpers of one app: one line
        }
        return RunningOverview(ramBytes: scoped.reclaimableBytes, processes: scoped.processCount,
                               stacks: scoped.dockerStacks,
                               cpuLastHour: cpus.isEmpty ? nil : cpus.reduce(0, +),
                               bootedSimulators: bootedSimulators,
                               rows: Array(rows(top).prefix(maxRows)), blockers: Array(blockers.prefix(2)))
    }

    /// Docker stacks in one row, an agent's sessions in one row, copies of an MCP server in one row, the
    /// processes left by one test runner in one row,
    /// anything else on its own.
    static func rows(_ items: [CleanItem]) -> [Row] {
        var order: [String] = []
        var members: [String: [CleanItem]] = [:]
        for i in items {
            let key: String
            if i.docker != nil {
                key = "docker"
            } else if let p = i.process, p.group == .session {
                key = "sessions:" + (p.agent ?? p.title)
            } else if let p = i.process, p.group == .mcpServer {
                key = "mcp:" + (p.groupKey ?? p.title) + "|" + i.safety.rawValue
            } else if case .leftTestRunner(let runner, _, _)? = i.process?.reason {
                key = "tests:" + runner
            } else {
                key = i.id
            }
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(i)
        }
        let rows = order.compactMap { key in members[key].flatMap { row(key, $0) } }
        return rows.sorted { a, b in
            // The heaviest first (impact = the higher of CPU 1 h and RAM), then CPU, then RAM.
            let ia = a.impact?.rawValue ?? 0, ib = b.impact?.rawValue ?? 0
            if ia != ib { return ia > ib }
            let ca = a.cpu ?? -1, cb = b.cpu ?? -1
            if ca != cb { return ca > cb }
            return (a.bytes ?? 0) > (b.bytes ?? 0)
        }
    }

    private static func row(_ key: String, _ items: [CleanItem]) -> Row? {
        guard let first = items.first else { return nil }
        let n = items.count
        let safety: Safety = items.contains { $0.safety == .review } ? .review : .safe
        let cpus = items.compactMap { $0.process?.cpuLastHour }
        let cpu: TimeInterval? = cpus.isEmpty ? nil : cpus.reduce(0, +)
        let bytes = items.contains { $0.process != nil } ? RunningState.heldBytes(items) : nil
        let repos = Array(Set(items.compactMap { $0.repoPath.map { ($0 as NSString).lastPathComponent } })).sorted()
        let place = repos.prefix(2).joined(separator: ", ") + (repos.count > 2 ? ", …" : "")
        if key == "docker" {
            let containers = items.reduce(0) { $0 + ($1.docker?.containerIDs.count ?? 0) }
            return Row(id: key, title: "Docker · " + RunningCopy.stacks(n),
                       detail: [place, containers == 1 ? L("1 container") : L("\(containers) containers")]
                           .filter { !$0.isEmpty }.joined(separator: " · "),
                       cpu: nil, bytes: nil, safety: safety, page: .docker)
        }
        guard let p = first.process else { return nil }
        let page: RunningPage = p.group == .mcpServer ? .mcp : (p.group == .devServer ? .dev : .sessions)
        let title: String
        if p.group == .session {
            let agent = p.agent ?? p.title
            title = n == 1 ? agent : L("\(agent) · \(String(n)) sessions")
        } else if n > 1 {
            title = L("\(p.title) · \(String(n)) left running")
        } else {
            title = p.configName ?? p.title
        }
        let reason = first.reason.components(separatedBy: " · ").first ?? first.reason
        let detail = [place, n == 1 ? reason : ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return Row(id: key, title: title, detail: detail.isEmpty ? reason : detail, cpu: cpu, bytes: bytes,
                   safety: safety, page: page)
    }

    /// The menu bar line: "Left running · 2.1 GB RAM · 23 processes"; nil when nothing can be stopped.
    var menuLine: String? {
        guard !rows.isEmpty else { return nil }
        var parts = [L("Left running")]
        if ramBytes > 0 { parts.append(L("\(Fmt.bytes(ramBytes)) RAM")) }
        if processes > 0 { parts.append(RunningCopy.processes(processes)) }
        if stacks > 0 { parts.append(RunningCopy.stacks(stacks)) }
        return parts.joined(separator: " · ")
    }
}

/// How much something left running weighs on the Mac, from CPU over the last hour and RAM
/// (SPEC §15.4): the heavier of the two decides. Shown as a four-step meter, green to red.
enum RunningImpact: Int, Comparable, CaseIterable {
    case light = 1, medium, high, heavy

    /// CPU over the last hour from which each level starts (≥ 20 min: a third of a core all hour).
    static let cpuSteps: [(RunningImpact, TimeInterval)] = [(.heavy, 20 * 60), (.high, 10 * 60), (.medium, 60)]
    /// RAM from which each level starts.
    static let ramSteps: [(RunningImpact, Int64)] = [(.heavy, 4_000_000_000), (.high, 1_500_000_000), (.medium, 250_000_000)]

    static func of(cpu: TimeInterval?, bytes: Int64?) -> RunningImpact? {
        guard cpu != nil || bytes != nil else { return nil }
        let byCPU = cpu.map { c in cpuSteps.first { c >= $0.1 }?.0 ?? .light } ?? .light
        let byRAM = bytes.map { b in ramSteps.first { b >= $0.1 }?.0 ?? .light } ?? .light
        return max(byCPU, byRAM)
    }

    static func < (a: RunningImpact, b: RunningImpact) -> Bool { a.rawValue < b.rawValue }

    var title: String {
        switch self {
        case .light: return L("Light", context: "impact")
        case .medium: return L("Medium", context: "impact")
        case .high: return L("High", context: "impact")
        case .heavy: return L("Heavy", context: "impact")
        }
    }
}
