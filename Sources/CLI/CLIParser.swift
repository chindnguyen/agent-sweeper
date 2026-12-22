import Foundation

// The `agent-sweeper` command (docs/guide/command-line.md). Its output is a contract for scripts and
// coding agents, so it is always English and is not looked up in the String Catalog.

/// Exit codes of the command. Never renumber them.
enum CLIExit: Int32 {
    case ok = 0
    /// Something went wrong that is not one of the cases below.
    case failed = 1
    /// Unknown command, option or value.
    case usage = 2
    /// The category is turned off in Settings, or is only cleaned in the app.
    case notAllowed = 3
    /// `--yes` without a list to clean, or with several and no code.
    case needsList = 4
    /// Another clean is running.
    case busy = 5
}

struct CLIError: Error, Equatable {
    var exit: CLIExit
    /// Stable, for `error.code` in JSON.
    var code: String
    var message: String

    static func usage(_ message: String) -> CLIError { CLIError(exit: .usage, code: "usage", message: message) }
}

enum CLICommand: Equatable {
    struct Scan: Equatable {
        /// Empty = every agent category turned on in Settings.
        var categories: [Category] = []
        var all = false
        var sizes = true
        var json = false
    }
    struct History: Equatable {
        var all = false
        var json = false
    }
    struct Clean: Equatable {
        /// Empty = caches, build and sessions.
        var categories: [Category] = []
        var yes = false
        /// Print every item with its paths. JSON always has them.
        var all = false
        /// Which list `--yes` means.
        var code: String?
        var json = false
    }
    case help
    case version
    case skill
    case scan(Scan)
    case history(History)
    case clean(Clean)
}

/// Strict on purpose: anything it does not know is an error, never ignored.
enum CLIParser {
    /// Names accepted on the command line, in display order. Running processes are not scanned here.
    static let categoryNames: [(name: String, category: Category)] = [
        ("worktrees", .worktrees), ("simulators", .simulators), ("caches", .caches), ("build", .build),
        ("sessions", .sessions), ("agent-data", .agentData), ("installers", .installers), ("screenshots", .screenshots),
    ]

    static func name(_ c: Category) -> String { categoryNames.first { $0.category == c }?.name ?? c.rawValue }

    /// `--json` was asked for, even when the rest of the line is wrong: the error is then JSON too.
    static func wantsJSON(_ args: [String]) -> Bool { args.contains("--json") }

    /// `args`: what the user typed after `agent-sweeper`.
    static func parse(_ args: [String]) throws -> CLICommand {
        guard let first = args.first else { return .help }
        let rest = Array(args.dropFirst())
        if ["help", "--help", "-h"].contains(first) { return .help }
        if rest.contains("--help") || rest.contains("-h") { return .help }
        switch first {
        case "--version", "version":
            if let extra = rest.first { throw CLIError.usage("unexpected argument: \(extra)") }
            return .version
        case "skill":
            if let extra = rest.first { throw unexpected(extra) }
            return .skill
        case "scan":
            var o = CLICommand.Scan()
            for a in rest {
                switch a {
                case "--json": o.json = true
                case "--all": o.all = true
                case "--no-sizes": o.sizes = false
                default:
                    let c = try category(a)
                    if !o.categories.contains(c) { o.categories.append(c) }
                }
            }
            return .scan(o)
        case "clean":
            var o = CLICommand.Clean()
            for a in rest {
                switch a {
                case "--json": o.json = true
                case "--yes": o.yes = true
                case "--all": o.all = true
                case _ where o.yes && o.code == nil && CLIListStore.isCode(a): o.code = a
                default:
                    let c = try category(a)
                    if !o.categories.contains(c) { o.categories.append(c) }
                }
            }
            // Must not be read as "clean everything".
            if o.yes, o.all { throw CLIError.usage("--all only shows the list; leave it out with --yes") }
            return .clean(o)
        case "history":
            var o = CLICommand.History()
            for a in rest {
                switch a {
                case "--json": o.json = true
                case "--all": o.all = true
                default: throw unexpected(a)
                }
            }
            return .history(o)
        default:
            throw CLIError.usage("unknown command: \(first)")
        }
    }

    private static func unexpected(_ a: String) -> CLIError {
        .usage(a.hasPrefix("-") ? "unknown option: \(a)" : "unexpected argument: \(a)")
    }

    private static func category(_ a: String) throws -> Category {
        if a.hasPrefix("-") { throw unexpected(a) }
        guard let c = categoryNames.first(where: { $0.name == a })?.category else {
            throw CLIError.usage("unknown category: \(a). Use: " + categoryNames.map(\.name).joined(separator: ", "))
        }
        return c
    }
}
