import AppKit

/// Is an app (by bundle id) running right now? Injected so tests never depend on what is open.
protocol RunningAppsChecking {
    func isRunning(_ bundleID: String) -> Bool
}

extension RunningAppsChecking {
    /// The first of `bundleIDs` that is running, if any.
    func firstRunning(_ bundleIDs: [String]) -> String? { bundleIDs.first(where: isRunning) }
}

struct SystemRunningApps: RunningAppsChecking {
    func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
}

/// Bundle ids of apps that own data Agent Sweeper looks at (SPEC §5.3).
enum KnownApp: String, CaseIterable {
    case claude = "com.anthropic.claudefordesktop"
    case cursor = "com.todesktop.230313mzl4w4u92"
    case vscode = "com.microsoft.VSCode"
    case windsurf = "com.exafunction.windsurf"
    case xcode = "com.apple.dt.Xcode"
    case simulator = "com.apple.iphonesimulator"

    var bundleID: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .cursor: return "Cursor"
        case .vscode: return "VS Code"
        case .windsurf: return "Windsurf"
        case .xcode: return "Xcode"
        case .simulator: return "Simulator"
        }
    }

    static func named(bundleID: String) -> String {
        KnownApp(rawValue: bundleID)?.displayName ?? bundleID
    }
}
