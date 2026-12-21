import AppKit

/// "Quit and reopen <app>" (SPEC §15.2 c): the only way to clear the extra MCP copies an agent app
/// holds. The app is asked to quit as with ⌘Q (it may ask the user, or refuse); it is never signalled
/// or forced. Only the agent apps Agent Sweeper knows, by bundle id.
enum AppRelaunch {
    enum Outcome: Equatable {
        case reopened
        /// Dev build: nothing was quit.
        case dryRun
        case notRunning
        /// Still running after the wait (it asked the user, or refused): it is not opened again.
        case didNotQuit
        case couldNotOpen
    }

    /// The apps that may hold MCP copies and can be reopened from here. VS Code is left out: its
    /// name also covers Insiders, which has another bundle id.
    static func app(named name: String) -> KnownApp? {
        [KnownApp.claude, .cursor, .windsurf].first { $0.displayName == name }
    }

    static func quitAndReopen(_ app: KnownApp, dryRun: Bool, wait: TimeInterval = 30) async -> Outcome {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
        guard let url = running.compactMap(\.bundleURL).first else { return .notRunning }
        if dryRun { return .dryRun }
        for a in running { _ = a.terminate() }
        let deadline = Date().addingTimeInterval(wait)
        while running.contains(where: { !$0.isTerminated }) {
            if Date() >= deadline { return .didNotQuit }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return .reopened
        } catch {
            return .couldNotOpen
        }
    }

    static func text(_ o: Outcome, app: String) -> String {
        switch o {
        case .reopened: return L("\(app) was quit and opened again.")
        case .dryRun: return L("Dry run: \(app) was not quit.")
        case .notRunning: return L("\(app) is not running.")
        case .didNotQuit: return L("\(app) did not quit, so it was not reopened.")
        case .couldNotOpen: return L("\(app) quit but could not be opened again. Open it yourself.")
        }
    }
}
