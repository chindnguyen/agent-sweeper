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

    /// Second line of a simulator row: the runtime first, then the live state or the reason
    /// ("iOS 26.1 · Xcode default device · installed DemoBudget"). nil for other categories.
    static func rowLine(_ item: CleanItem) -> String? {
        guard item.category == .simulators, let u = item.simulator else { return nil }
        guard let runtime = u.runtime else { return line(u) }
        return runtime + " · " + (line(u) ?? item.reason)
    }

    /// The simulators named like `item`, itself included, sorted by runtime then UDID. Xcode makes
    /// one set of default devices per runtime, so the same name often shows up once per iOS version.
    static func sameName(_ item: CleanItem, in all: [CleanItem]) -> [CleanItem] {
        guard item.category == .simulators else { return [item] }
        return all.filter { $0.category == .simulators && $0.title == item.title }
            .sorted { ($0.simulator?.runtime ?? "", $0.id) < ($1.simulator?.runtime ?? "", $1.id) }
    }

    /// Tooltip of the "×2" badge: one per runtime, or real duplicates on the same runtime.
    static func sameNameHelp(_ copies: [CleanItem]) -> String {
        let name = copies.first?.title ?? ""
        let runtimes = copies.compactMap { $0.simulator?.runtime }
        let distinct = unique(runtimes)
        if runtimes.count == copies.count, distinct.count == copies.count {
            return L("\(copies.count) simulators are named \(name), one per runtime: \(distinct.joined(separator: ", ")). Each has its own apps and data.")
        }
        if distinct.count == 1, runtimes.count == copies.count {
            return L("\(copies.count) simulators are named \(name) on \(distinct[0]): duplicates, each with its own apps and data.")
        }
        return L("\(copies.count) simulators are named \(name). Each has its own apps and data; open a row to see its runtime and UDID.")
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
