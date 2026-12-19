import Foundation

// MARK: - Wording of a simulator's live state

enum SimulatorUsageCopy {
    /// "Claude, xcodebuild test (Claude Code)"
    static func clients(_ u: SimulatorUsage) -> String { u.clients.map(\.name).joined(separator: ", ") }

    /// "DemoBudget, Notes"
    /// Same name once (a dev and a release build of one app read "Demo", not "Demo, Demo").
    static func apps(_ u: SimulatorUsage) -> String { unique(u.apps.map(\.name)).joined(separator: ", ") }

    static func unique(_ names: [String]) -> [String] {
        var out: [String] = []
        for n in names where !out.contains(n) { out.append(n) }
        return out
    }

    /// Detail line under a Booted row: "Used by Claude · running DemoBudget", or
    /// "Running · no tool holding it". nil when the device is not running.
    static func line(_ u: SimulatorUsage?, repos: [String: RepoInfo] = [:]) -> String? {
        guard let u, u.booted else { return nil }
        var parts: [String] = [u.clients.isEmpty ? L("Running · no tool holding it") : L("Used by \(clients(u))")]
        if !u.apps.isEmpty { parts.append(L("running \(apps(u))")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Shut down confirmation

/// The "Shut down simulator?" sheet: what is stopped, who is using it, and the extra checkbox when a
/// tool still holds it. Cancel is the default; the Shut down button never is.
struct ShutdownModel {
    /// Booted simulators only.
    let items: [CleanItem]
    var acknowledged = false

    init(items: [CleanItem]) {
        self.items = items.filter(\.canShutDown)
    }

    /// Tools holding any of the simulators, in order, without duplicates.
    var clients: [String] {
        var out: [String] = []
        for i in items { for c in i.simulator?.clients ?? [] where !out.contains(c.name) { out.append(c.name) } }
        return out
    }

    var apps: [String] {
        var out: [String] = []
        for i in items { for a in i.simulator?.apps ?? [] where !out.contains(a.name) { out.append(a.name) } }
        return out
    }

    /// A tool still holds a simulator: the button stays locked until the user ticks the checkbox.
    var requiresAcknowledgement: Bool { !clients.isEmpty }

    var canConfirm: Bool { !items.isEmpty && (!requiresAcknowledgement || acknowledged) }

    /// "I understand Claude is using this simulator"
    var ackText: String {
        let names = clients.joined(separator: ", ")
        return items.count == 1 ? L("I understand \(names) is using this simulator")
                                : L("I understand \(names) is using these simulators")
    }

    var title: String {
        items.count == 1 ? L("Shut down \(items[0].title)?") : L("Shut down \(items.count) simulators?")
    }

    var confirmTitle: String { items.count == 1 ? L("Shut down") : L("Shut down \(items.count)") }

    /// The requests handed to the Executor.
    var requests: [CleanItem] { items.compactMap { $0.shutdownRequest() } }
}
