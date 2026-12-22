import Foundation

/// Entry point. The `agent-sweeper` command (`--cli`, from the wrapper script) runs and exits.
/// `--scan-json` runs the read-only scan and exits before any UI or
/// UserDefaults write can happen; otherwise the SwiftUI app starts.
@main
enum AppMain {
    static func main() {
        if let args = CLI.arguments(CommandLine.arguments) {
            exit(CLI.main(args))
        }
        if CommandLine.arguments.contains(ScanJSON.flag) {
            exit(ScanJSON.run())
        }
        AgentSweeperApp.main()
    }
}
