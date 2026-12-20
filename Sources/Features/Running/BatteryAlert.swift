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
    var mcpServers = 0
    /// RAM held by `safe` and `review` processes.
    var ramBytes: Int64 = 0
    /// A sleep blocker held for more than two hours.
    var blocker: String?

    static let ramThreshold: Int64 = 1_000_000_000
    static let blockerThreshold: TimeInterval = 2 * 3600
    /// Docker is not read in the background: its last answer counts only while this recent.
    static let dockerFreshness: TimeInterval = 3600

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
            case .task, .sleepBlocker: break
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
        if mcpServers > 0 { out.append(mcpServers == 1 ? L("1 MCP server") : L("\(mcpServers) MCP servers")) }
        return out
    }

    static func list(_ parts: [String]) -> String {
        guard parts.count > 1 else { return parts.first ?? "" }
        return L("\(parts.dropLast().joined(separator: ", ")) and \(parts[parts.count - 1])")
    }

    /// The page "Review…" opens: the one holding what triggered the notice.
    var page: RunningPage {
        if stacks > 0 && spinning == 0 && devServers == 0 && sessions == 0 && mcpServers == 0 { return .docker }
        if devServers > 0 && sessions == 0 && spinning == 0 { return .dev }
        return .sessions
    }
}

/// At most one notification per unplug and per 2 hours; nothing on power (SPEC §15.5).
struct BatteryAlertGate: Equatable {
    static let minInterval: TimeInterval = 2 * 3600

    private(set) var onBattery = false
    private(set) var postedThisUnplug = false
    private(set) var lastPost: Date?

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
        guard let last = lastPost else { return true }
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
        if !parts.isEmpty { body.append(L("On battery: \(BatteryFindings.list(parts)) still running.")) }
        if f.ramBytes > 0 { body.append(L("They hold \(Fmt.bytes(f.ramBytes)) of RAM.")) }
        if let b = f.blocker { body.append(b + ".") }
        if body.isEmpty { body.append(L("On battery: something agents left running is still going.")) }
        return AppNotification(id: batteryID, kind: .batteryRunning,
                               title: devTitle(L("Still running on battery"), env),
                               body: body.joined(separator: " "),
                               actions: [Action(id: .reviewRunning, title: L("Review…"), prominent: true)],
                               info: ["page": f.page.rawValue])
    }
}

/// Runs battery mode: on unplugging and every `battery.recheckMinutes` on battery, reads what runs
/// (processes only) and, once the read lands, posts the notice if the gate allows it. The power
/// source is fed in by the app (`PowerSourceWatcher`), so tests drive it directly.
@MainActor
final class BatteryController {
    private(set) var gate = BatteryAlertGate()
    private var pending = false
    private var timer: Timer?
    private let store: SweeperStore
    private let enabled: () -> Bool
    private let recheckMinutes: () -> Int
    private let environment: AppEnvironment
    private let post: (AppNotification) -> Void
    private let now: () -> Date

    init(store: SweeperStore, enabled: @escaping () -> Bool, recheckMinutes: @escaping () -> Int,
         environment: AppEnvironment, now: @escaping () -> Date = Date.init, post: @escaping (AppNotification) -> Void) {
        self.store = store
        self.enabled = enabled
        self.recheckMinutes = recheckMinutes
        self.environment = environment
        self.now = now
        self.post = post
    }

    var isWaitingForRead: Bool { pending }

    func powerChanged(onBattery: Bool) {
        let unplugged = gate.powerChanged(onBattery: onBattery)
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
        guard enabled(), store.runningEnabled, gate.mayPost(now: now()) else { return }
        let unheld = store.scan(.simulators).items.filter { $0.simulator?.isUnheld == true }.count
        let findings = BatteryFindings.make(store.running, unheldSimulators: unheld, now: now())
        guard findings.worthNotifying else { return }
        post(AppNotification.battery(findings, environment: environment))
        gate.didPost(now: now())
    }
}
