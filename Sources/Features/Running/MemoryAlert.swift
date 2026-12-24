import Foundation

// MARK: - Memory warning (SPEC §15.5a)
//
// A group of processes an agent started (one session's commands, or what a test run left behind) that
// holds a large part of the Mac's memory. The Sessions & tasks page shows it, and one notification
// says so. It reads what the app already read, and never stops anything.

/// Processes that belong together and hold a lot of memory.
struct HeavyMemory: Equatable, Identifiable {
    /// Stable while the group exists: the session it runs in, or the runner that left it.
    var id: String
    /// "vitest", "node"…
    var program: String
    var processes: Int
    var bytes: Int64
    /// Folder name where the largest of them runs.
    var place: String?
    /// The agent whose session is still running them; nil when they were left behind.
    var agent: String?
    /// Left behind, but a whole test run rather than workers without one: it may still be going.
    var runMayBeGoing = false

    /// Worth a warning only when it lasts.
    var mayBeWorking: Bool { agent != nil || runMayBeGoing }

    /// At least a quarter of the Mac's memory, and never under 4 GB.
    static func threshold(physicalMemory: UInt64) -> Int64 { max(4_000_000_000, Int64(clamping: physicalMemory / 4)) }

    var title: String { L("\(program) holds \(Fmt.bytes(bytes)) of RAM") }

    var detail: String {
        let count = RunningCopy.processes(processes) + (place.map { " · " + $0 } ?? "")
        if let agent { return L("\(count). Started by a \(agent) session that is still open, so it may still be working.") }
        if runMayBeGoing { return L("\(count). Left running after what started it exited, but it may still be working.") }
        return L("\(count). Left over from a run that has ended.")
    }

    /// The groups over `threshold`, the largest first. `items` are the rows of the same snapshot.
    static func find(_ snap: ProcessSnapshot, items: [RunningItem], threshold: Int64) -> [HeavyMemory] {
        var out: [HeavyMemory] = []
        func add(_ id: String, _ members: [RunningProcess], agent: String?, name: String? = nil, runMayBeGoing: Bool = false) {
            let bytes = members.reduce(Int64(0)) { $0 + $1.rssBytes }
            guard bytes >= threshold, let top = members.max(by: { $0.rssBytes < $1.rssBytes }) else { return }
            let place = top.cwd.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 }
            out.append(HeavyMemory(id: id, program: name ?? RunningClassifier.testRunner(top.args)?.name ?? top.executableName,
                                   processes: members.count, bytes: bytes, place: place, agent: agent, runMayBeGoing: runMayBeGoing))
        }
        func tree(_ pid: Int32) -> [RunningProcess] { (snap.processes[pid].map { [$0] } ?? []) + snap.descendants(of: pid) }

        // What a session's commands hold: not the session itself, nor its MCP servers.
        let servers = Set(items.filter { $0.group == .mcpServer }.flatMap { tree($0.identity.pid) }.map(\.pid))
        for s in items where s.group == .session {
            add("session:" + s.id, snap.descendants(of: s.identity.pid).filter { !servers.contains($0.pid) }, agent: s.agent ?? s.title)
        }
        // What test runs left behind, all the processes of one runner together.
        var left: [String: [Int32: RunningProcess]] = [:]
        var going = Set<String>()
        let sessions = Set(items.filter { $0.group == .session }.map(\.identity.pid))
        var names: [String: String] = [:]
        for i in items {
            guard case .leftTestRunner(let runner, let worker, _) = i.reason else { continue }
            // Jest's workers lose its name once their run is gone: still the same group, told about once.
            let key = runner == RunningClassifier.jestWorker ? "jest" : runner
            if names[key] == nil || runner == key { names[key] = runner }
            if !worker { going.insert(key) }
            let root = snap.processes[i.identity.pid].map { [$0] } ?? []
            for p in root + snap.descendants(of: i.identity.pid, stopAt: sessions) { left[key, default: [:]][p.pid] = p }
        }
        for (runner, members) in left { add("tests:" + runner, Array(members.values), agent: nil, name: names[runner], runMayBeGoing: going.contains(runner)) }
        return out.sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
    }
}

/// Which groups to tell about: once each until it is gone, at most every 2 hours for the same one. What
/// may still be working only when it still holds it 10 minutes later: a build or a test run may need it
/// for a moment.
struct MemoryAlertGate: Equatable {
    static let minInterval: TimeInterval = 2 * 3600
    static let liveDelay: TimeInterval = 10 * 60

    private var since: [String: Date] = [:]
    private var told: Set<String> = []
    private var lastPost: [String: Date] = [:]

    /// The groups to tell about after this read. While `enabled` is false they are only followed.
    mutating func due(_ groups: [HeavyMemory], enabled: Bool, now: Date) -> [HeavyMemory] {
        let ids = Set(groups.map(\.id))
        since = since.filter { ids.contains($0.key) }
        told.formIntersection(ids)
        lastPost = lastPost.filter { now.timeIntervalSince($0.value) < Self.minInterval }
        var out: [HeavyMemory] = []
        for g in groups {
            let first = since[g.id] ?? now
            since[g.id] = first
            guard enabled, !told.contains(g.id), lastPost[g.id] == nil,
                  !g.mayBeWorking || now.timeIntervalSince(first) >= Self.liveDelay else { continue }
            told.insert(g.id)
            lastPost[g.id] = now
            out.append(g)
        }
        return out
    }
}

extension AppNotification {
    static func memory(_ g: HeavyMemory, environment env: AppEnvironment) -> AppNotification {
        AppNotification(id: "memory." + g.id, kind: .memoryHeavy, title: devTitle(g.title, env), body: g.detail,
                        actions: [Action(id: .reviewRunning, title: L("Review…"), prominent: true)],
                        info: ["page": RunningPage.sessions.rawValue])
    }
}

/// Posts the memory warnings after each read of what runs.
@MainActor
final class MemoryAlertController {
    private var gate = MemoryAlertGate()
    private let store: SweeperStore
    private let enabled: () -> Bool
    private let environment: AppEnvironment
    private let now: () -> Date
    private let post: (AppNotification) -> Void

    init(store: SweeperStore, enabled: @escaping () -> Bool, environment: AppEnvironment,
         now: @escaping () -> Date = Date.init, post: @escaping (AppNotification) -> Void) {
        self.store = store
        self.enabled = enabled
        self.environment = environment
        self.now = now
        self.post = post
    }

    func readLanded() {
        // A read that failed says nothing about what runs: the gate keeps what it knows.
        guard let heavy = store.running?.heavy else { return }
        for g in gate.due(heavy, enabled: enabled(), now: now()) {
            post(AppNotification.memory(g, environment: environment))
        }
    }
}
