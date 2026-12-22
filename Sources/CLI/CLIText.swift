import Foundation

/// The text the command prints for people.
enum CLIText {
    static let help = """
    Agent Sweeper finds what coding agents leave behind on this Mac.

    Usage:
      agent-sweeper scan [category…]    What is there, and what can be cleaned. Changes nothing.
      agent-sweeper clean [category…]   List what can be cleaned safely, then ask. Without a terminal it only
                                        lists, and prints the command that cleans that list.
      agent-sweeper clean --yes [code]  Clean the list just shown, without asking.
      agent-sweeper history             The latest cleanups.
      agent-sweeper skill               Print a skill that teaches coding agents to use this command.
      agent-sweeper --version
      agent-sweeper help

    Categories: \(CLIParser.categoryNames.map(\.name).joined(separator: ", "))
      With no category, scan reads every agent category turned on in Settings.
      clean takes caches, build and sessions (the default) and worktrees (only when named).

    Options:
      --json        Print JSON, for scripts and agents.
      --all         List every item with its path. It does not change what is cleaned.
      --no-sizes    scan only: skip measuring folders; much faster.

    Tiers: safe (nothing is lost that cannot be got back), review (look first), keep (in use or unfinished).
    Exit codes: 0 ok, 1 failed, 2 wrong command or option, 3 category off in Settings or only
    cleaned in the app, 4 no list to clean (run clean first), 5 another clean is running.
    """

    /// Titles come from package.json, transcripts and folder names: no control or direction characters
    /// may reach the terminal.
    static func clean(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.properties.generalCategory != .format
                && $0.properties.generalCategory != .lineSeparator && $0.properties.generalCategory != .paragraphSeparator
        }))
    }

    /// Reasons may name a path ("Worktree deleted · /…"): shown from `~`, as paths are.
    static func reason(_ s: String, home: String) -> String {
        clean(s.components(separatedBy: " · ").map { Fmt.abbreviate($0, home: home) }.joined(separator: " · "))
    }

    static func bytes(_ b: Int64?) -> String { b == nil ? "?" : Fmt.bytes(b, vietnamese: false) }
    static func items(_ n: Int) -> String { n == 1 ? "1 item" : "\(n) items" }

    static func pad(_ s: String, _ width: Int, right: Bool = false) -> String {
        let fill = String(repeating: " ", count: max(0, width - s.count))
        return right ? fill + s : s + fill
    }

    static func scan(_ o: CLIScanOutput, home: String) -> String {
        var out: [String] = []
        let total = o.summary.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let size = o.sizes == .none ? "" : ", " + bytes(total) + (o.sizes == .partial ? " so far" : "")
        out.append("FOUND: \(items(o.totalItems))\(size). Nothing has been changed.")
        out.append("")
        out.append(pad("Category", 14) + pad("Safe", 18, right: true) + pad("Review", 18, right: true) + pad("Kept", 8, right: true))
        for s in o.summary {
            out.append(pad(s.category, 14) + pad(cell(s.safe, s.safeBytes), 18, right: true)
                       + pad(cell(s.review, s.reviewBytes), 18, right: true) + pad(String(s.keep), 8, right: true))
        }
        if !o.items.isEmpty {
            out.append("")
            out.append(!o.truncated ? "ITEMS" : o.sizes == .none ? "ITEMS THAT CAN BE CLEANED" : "LARGEST ITEMS THAT CAN BE CLEANED")
            for i in o.items {
                out.append("  " + pad(bytes(i.bytes), 8, right: true) + "  " + pad(i.tier.rawValue, 6) + "  "
                           + pad(i.category, 11) + "  " + clean(i.title))
                out.append("            " + clean(Fmt.abbreviate(i.path, home: home)))
                out.append("            " + reason(i.reason, home: home))
            }
        }
        if o.truncated {
            out.append("")
            out.append("\(o.items.count) of \(items(o.totalItems)) listed. See them all: agent-sweeper scan --all")
        }
        for (c, why) in (o.problems ?? [:]).sorted(by: { $0.key < $1.key }) {
            out.append("")
            out.append("Incomplete: \(c): \(clean(why))")
        }
        if o.sizes == .partial {
            out.append("")
            out.append("Time ran out and some sizes (?) are missing. Run the command again to go on from here.")
            out.append("If they stay missing, run it in a terminal, where there is no time limit.")
        }
        return out.joined(separator: "\n")
    }

    private static func cell(_ count: Int, _ size: Int64?) -> String {
        guard count > 0, let size else { return String(count) }
        return "\(count) (\(bytes(size)))"
    }

    static func history(_ o: CLIHistoryOutput) -> String {
        guard !o.entries.isEmpty else { return "No cleanups yet." }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var out = o.entries.map { e in
            let what = e.dryRun == true ? "dry run" : e.result.rawValue
            return f.string(from: e.date) + "  " + pad(what, 8) + pad(bytes(e.bytes), 9, right: true) + "  "
                + pad(e.category, 11) + "  " + clean(e.path) + " (" + clean(e.reason) + ")"
        }
        if o.truncated {
            out.append("")
            out.append("\(o.entries.count) of \(o.totalEntries) entries. See them all: agent-sweeper history --all")
        }
        return out.joined(separator: "\n")
    }
}
