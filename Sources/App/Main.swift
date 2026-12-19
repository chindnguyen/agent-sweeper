import Foundation

/// Entry point. `--scan-json` runs the read-only scan and exits before any UI or
/// UserDefaults write can happen; otherwise the SwiftUI app starts.
@main
enum AppMain {
    static func main() {
        if CommandLine.arguments.contains(ScanJSON.flag) {
            exit(ScanJSON.run())
        }
        AgentSweeperApp.main()
    }
}
