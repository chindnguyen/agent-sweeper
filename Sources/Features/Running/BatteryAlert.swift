import Foundation

// MARK: - Battery mode (SPEC §15.5)
//
// On unplugging, and again every `battery.recheckMinutes` while on battery, the app reads what runs
// (processes only: Docker is never asked in the background) and posts at most one notification
// when something worth a look is still running. It never stops anything.

struct BatteryFindings: Equatable {
    /// Booted simulators no tool holds.
    var simulators = 0
    /// Docker stacks from the last read of the Docker page, if recent.
    var stacks = 0
    var devServers = 0
    /// Tasks using a full CPU core.
    var spinning = 0
    var sessions = 0
    /// Other tasks outside a listed session (stuck, no progress, still running).
    var tasks = 0
    var mcpServers = 0
    /// RAM held by `safe` and `review` processes.
    var ramBytes: Int64 = 0
    /// A sleep blocker held for more than two hours.
    var blocker: String?

    static let ramThreshold: Int64 = 1_000_000_000
    static let blockerThreshold: TimeInterval = 2 * 3600
    /// Docker is not read in the background: its last answer counts only while this recent.
    static let dockerFreshness: TimeInterval = 3600
    /// Simulators come from the last disk scan: they count only while it is this recent.
    static let simulatorFreshness: TimeInterval = 3600

    /// SPEC §15.5: a spinning task, a Docker stack, an unheld booted simulator, ≥ 1 GB of RAM in
    /// what can be stopped, or a sleep blocker held over 2 h.
    var worthNotifying: Bool {
        spinning > 0 || stacks > 0 || simulators > 0 || ramBytes >= Self.ramThreshold || blocker != nil
    }

    static func make(_ state: RunningState?, unheldSimulators: Int, now: Date) -> BatteryFindings {
        var f = BatteryFindings(simulators: unheldSimulators)
        guard let state else { return f }
        let dockerFresh = state.dockerAt.map { now.timeIntervalSince($0) <= dockerFreshness } ?? false
        let stoppable = state.items.filter { $0.safety != .keep && $0.process?.group != .sleepBlocker }
        // Rows a listed session started stop with it: counted inside the session.
        let sessions = Set(stoppable.compactMap { $0.process?.group == .session ? $0.process?.id : nil })
        for i in stoppable {
            if i.docker != nil {
                if dockerFresh { f.stacks += 1 }
                continue
            }
            guard let p = i.process else { continue }
            switch p.reason {
            case .spinning, .spinningOrphan: f.spinning += 1; continue
            default: break
            }
            if let s = p.sessionID, sessions.contains(s) { continue }
            switch p.group {
            case .session: f.sessions += 1
            case .devServer: f.devServers += 1
            case .mcpServer: f.mcpServers += 1
            case .task: f.tasks += 1
            case .sleepBlocker: break
            }
        }
        f.ramBytes = RunningState(items: stoppable.filter { $0.process != nil }, problem: nil, docker: nil, at: now).reclaimableBytes
        let held = state.items.filter { ($0.process?.duration ?? 0) > blockerThreshold && $0.process?.group == .sleepBlocker }
        if let b = held.max(by: { ($0.process?.duration ?? 0) < ($1.process?.duration ?? 0) }) { f.blocker = b.reason }
        return f
    }

    /// "2 simulators, 5 Docker stacks and 3 dev servers".
    var parts: [String] {
        var out: [String] = []
        if simulators > 0 { out.append(simulators == 1 ? L("1 simulator") : L("\(simulators) simulators")) }
        if stacks > 0 { out.append(stacks == 1 ? L("1 Docker stack") : L("\(stacks) Docker stacks")) }
        if spinning > 0 { out.append(spinning == 1 ? L("1 task using a full CPU core") : L("\(spinning) tasks using a full CPU core")) }
        if devServers > 0 { out.append(devServers == 1 ? L("1 dev server") : L("\(devServers) dev servers")) }
        if sessions > 0 { out.append(sessions == 1 ? L("1 agent session") : L("\(sessions) agent sessions")) }
        if tasks > 0 { out.append(tasks == 1 ? L("1 agent task") : L("\(tasks) agent tasks")) }
        if mcpServers > 0 { out.append(mcpServers == 1 ? L("1 MCP server") : L("\(mcpServers) MCP servers")) }
        return out
    }

    static func list(_ parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return L("\(parts.dropLast().joined(separator: ", ")) and \(parts[parts.count - 1])")
    }

    /// The Running page "Review…" opens: the one holding most of what was listed. Nil when only
    /// simulators or a sleep blocker were found: they are not on a Running page.
    var page: RunningPage? {
        let rows: [(RunningPage, Int)] = [(.sessions, sessions + tasks + spinning), (.mcp, mcpServers),
                                          (.dev, devServers), (.docker, stacks)]
        guard let best = rows.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        return rows.first { $0.1 == best.1 }?.0   // ties go to the first page of the sidebar
    }

    /// What a click on the notice opens: `page` for a Running page, else `category` for the
    /// Simulators page, else the Overview (where the sleep blocker line is).
    var info: [String: String] {
        if let page { return ["page": page.rawValue] }
        if simulators > 0 { return ["category": Category.simulators.rawValue] }
        return [:]
    }
}

/// At most one notification per unplug and per 2 hours; nothing on power (SPEC §15.5).
struct BatteryAlertGate: Equatable {
    static let minInterval: TimeInterval = 2 * 3600

    private(set) var onBattery = false
    private(set) var postedThisUnplug = false
    private(set) var lastPost: Date?

    init(lastPost: Date? = nil) { self.lastPost = lastPost }

    /// The power source when the app starts: launching on battery is not an unplug.
    mutating func start(onBattery battery: Bool) { onBattery = battery }

    /// Returns true when the Mac just switched to battery.
    @discardableResult
    mutating func powerChanged(onBattery battery: Bool) -> Bool {
        let unplugged = battery && !onBattery
        if unplugged { postedThisUnplug = false }
        onBattery = battery
        return unplugged
    }

    func mayPost(now: Date) -> Bool {
        guard onBattery, !postedThisUnplug else { return false }
        // A post dated in the future (the clock was ahead) does not hold notices back.
        guard let last = lastPost, last <= now else { return true }
        return now.timeIntervalSince(last) >= Self.minInterval
    }

    mutating func didPost(now: Date) {
        postedThisUnplug = true
        lastPost = now
    }
}

extension AppNotification {
    static let batteryID = "battery.running"

    /// "On battery: 2 simulators, 5 Docker stacks and 3 dev servers still running".
    static func battery(_ f: BatteryFindings, environment env: AppEnvironment) -> AppNotification {
        var body: [String] = []
        let parts = f.parts
        if parts.isEmpty { body.append(L("On battery: something agents left running is still going.")) }
        else { body.append(L("On battery: \(BatteryFindings.list(parts)) still running.")) }
        if f.ramBytes > 0 { body.append(L("Processes that can be stopped hold \(Fmt.bytes(f.ramBytes)) of RAM.")) }
        if let b = f.blocker { body.append(b + ".") }
        return AppNotification(id: batteryID, kind: .batteryRunning,
                               title: devTitle(L("Still running on battery"), env),
                               body: body.joined(separator: " "),
                               actions: [Action(id: .reviewRunning, title: L("Review…"), prominent: true)],
                               info: f.info)
    }
}

/// Runs battery mode: on unplugging and every `battery.recheckMinutes` on battery, reads what runs
/// (processes only) and, once the read lands, posts the notice if the gate allows it. The power
/// source is fed in by the app (`PowerSourceWatcher`), so tests drive it directly.
@MainActor
final class BatteryController {
    private(set) var gate: BatteryAlertGate
    private var pending = false
    /// The first power reading comes from the app's start, not from an unplug.
    private var started = false
    private var timer: Timer?
    private let store: SweeperStore
    private let enabled: () -> Bool
    private let recheckMinutes: () -> Int
    private let environment: AppEnvironment
    private let post: (AppNotification) -> Void
    private let now: () -> Date
    private let lastPostChanged: (Date) -> Void

    /// `lastPost` and `lastPostChanged` keep the 2-hour limit across launches.
    init(store: SweeperStore, enabled: @escaping () -> Bool, recheckMinutes: @escaping () -> Int,
         environment: AppEnvironment, now: @escaping () -> Date = Date.init,
         lastPost: Date? = nil, lastPostChanged: @escaping (Date) -> Void = { _ in },
         post: @escaping (AppNotification) -> Void) {
        self.gate = BatteryAlertGate(lastPost: lastPost)
        self.lastPostChanged = lastPostChanged
        self.store = store
        self.enabled = enabled
        self.recheckMinutes = recheckMinutes
        self.environment = environment
        self.now = now
        self.post = post
    }

    var isWaitingForRead: Bool { pending }

    func powerChanged(onBattery: Bool) {
        let unplugged: Bool
        if started {
            unplugged = gate.powerChanged(onBattery: onBattery)
        } else {
            // Launched on battery (login, a relaunch after an update): only the rechecks run.
            started = true
            gate.start(onBattery: onBattery)
            unplugged = false
        }
        guard onBattery else {
            timer?.invalidate()
            timer = nil
            pending = false
            return
        }
        if unplugged { check() }
        if timer == nil { schedule() }
    }

    private func schedule() {
        timer?.invalidate()
        let interval = TimeInterval(max(1, recheckMinutes())) * 60
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // The interval was changed in Settings: the next checks follow it.
                if TimeInterval(max(1, self.recheckMinutes())) * 60 != interval { self.schedule() }
                self.check()
            }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Reads what runs (SPEC §15.6: a snapshot on a power source change); the read lands in `readLanded`.
    func check() {
        guard enabled(), store.runningEnabled, gate.mayPost(now: now()) else { return }
        pending = true
        store.refreshRunning()   // never Docker: its last answer counts only while recent
    }

    /// Called after each read of what runs.
    func readLanded() {
        guard pending else { return }
        pending = false
        guard enabled(), store.runningEnabled, let running = store.running, gate.mayPost(now: now()) else { return }
        // The simulator list comes from the last disk scan: an old one may name simulators shut down since.
        let scanFresh = store.scannedAt[.simulators].map { now().timeIntervalSince($0) <= BatteryFindings.simulatorFreshness } ?? false
        let unheld = scanFresh ? store.scan(.simulators).items.filter { $0.simulator?.isUnheld == true }.count : 0
        let findings = BatteryFindings.make(running, unheldSimulators: unheld, now: now())
        guard findings.worthNotifying else { return }
        post(AppNotification.battery(findings, environment: environment))
        let t = now()
        gate.didPost(now: t)
        lastPostChanged(t)
    }
}
