import Foundation
import Darwin

// MARK: - Running processes: one read-only snapshot (SPEC §15.1)
//
// A snapshot is what the app sees of the current user's processes at one moment: `ps` for the table,
// `proc_pidinfo` for the exact start time and the working directory, `lsof` for listening TCP ports
// and `pmset -g assertions` for sleep blockers. Everything that touches the system sits behind
// `CommandRunning` and `ProcessDetailsReading`, so tests build snapshots from text and never read the
// machine. Reading never sends a signal and never reads the environment of another process.
//
// The older `ProcessTable` (pid, ppid, args) stays as it is for simulator clients and caches.

/// A process is the same process only if both its pid and its start time match: pids are reused.
struct ProcessIdentity: Hashable, Codable {
    var pid: Int32
    var start: Date
}

/// One process of the current user, as read in a snapshot.
struct RunningProcess: Equatable {
    var pid: Int32
    var ppid: Int32
    var pgid: Int32
    var uid: UInt32
    /// Exact start time (`proc_pidinfo`, microseconds) when available, otherwise `ps lstart` (seconds).
    var start: Date
    /// `ps stat`: `S` sleeping, `R` running, `T` stopped (for example blocked reading a terminal)…
    var stat: String
    /// Total CPU time (user + system), in seconds.
    var cpuTime: TimeInterval
    /// Memory the process holds, as Activity Monitor shows it (physical footprint: compressed and
    /// swapped pages count). The resident size from `ps` when that cannot be read.
    var rssBytes: Int64
    /// Full command line, unmasked. Shown and stored only through `SecretMasker`.
    var args: String
    var cwd: String?
    /// Controlling terminal (`ttys003`), nil when it has none (`??`).
    var tty: String? = nil

    var identity: ProcessIdentity { ProcessIdentity(pid: pid, start: start) }
    var executableName: String { ProcessTable.executableName(args) }
    var maskedArgs: String { SecretMasker.mask(args) }
}

/// One sleep assertion from `pmset -g assertions` ("Listed by owning process").
struct SleepAssertion: Equatable, Codable {
    /// The process that holds the assertion (it may be a system daemon acting for `createdFor`).
    var pid: Int32
    var processName: String
    /// `PreventUserIdleSystemSleep`, `NoIdleSleepAssertion`, `PreventSystemSleep`…
    var type: String
    var name: String
    /// How long it has been held, when pmset prints it.
    var age: TimeInterval?
    /// "Created for PID: n": the process the assertion was taken for.
    var createdFor: Int32?

    /// The process to attribute the assertion to.
    var ownerPID: Int32 { createdFor ?? pid }

    /// Types that keep the Mac (not only the display) awake.
    /// (`PreventUserIdleSleep` is the older name coreaudiod still uses, for example for a simulator's audio.)
    static let preventsSleep: Set<String> = ["PreventUserIdleSystemSleep", "PreventUserIdleSleep", "NoIdleSleepAssertion",
                                             "PreventSystemSleep"]
}

/// The processes of the current user at one moment, with their listening ports and sleep blockers.
struct ProcessSnapshot {
    let takenAt: Date
    let uid: UInt32
    let processes: [Int32: RunningProcess]
    /// pid → listening TCP ports, sorted.
    let listeningPorts: [Int32: [Int]]
    let sleepAssertions: [SleepAssertion]
    /// pids of running launchd jobs (`launchctl list`): never orphans, even with ppid 1.
    let launchdJobPIDs: Set<Int32>
    /// pid → direct children, sorted by pid.
    let children: [Int32: [Int32]]

    init(takenAt: Date, uid: UInt32, processes: [RunningProcess], listeningPorts: [Int32: [Int]] = [:],
         sleepAssertions: [SleepAssertion] = [], launchdJobPIDs: Set<Int32> = []) {
        self.takenAt = takenAt
        self.uid = uid
        var byPID: [Int32: RunningProcess] = [:]
        for p in processes { byPID[p.pid] = p }
        self.processes = byPID
        self.listeningPorts = listeningPorts
        self.sleepAssertions = sleepAssertions
        self.launchdJobPIDs = launchdJobPIDs
        var kids: [Int32: [Int32]] = [:]
        for p in processes where p.ppid != p.pid { kids[p.ppid, default: []].append(p.pid) }
        for k in kids.keys { kids[k]!.sort() }
        self.children = kids
    }

    /// The process and its ancestors in this snapshot, nearest first (stops at pid 1, a parent that is
    /// not in the snapshot, or a loop).
    func chain(from pid: Int32) -> [RunningProcess] {
        var out: [RunningProcess] = []
        var seen = Set<Int32>()
        var cur = processes[pid]
        while let p = cur, seen.insert(p.pid).inserted {
            out.append(p)
            if p.ppid <= 1 { break }
            cur = processes[p.ppid]
        }
        return out
    }

    /// Every descendant of `pid` (not `pid` itself), breadth first.
    /// Without the processes in `stopAt` and what is below them.
    func descendants(of pid: Int32, stopAt: Set<Int32> = []) -> [RunningProcess] {
        var out: [RunningProcess] = []
        var queue = children[pid] ?? []
        var seen: Set<Int32> = [pid]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            guard seen.insert(next).inserted, !stopAt.contains(next), let p = processes[next] else { continue }
            out.append(p)
            queue.append(contentsOf: children[next] ?? [])
        }
        return out
    }

    func ports(of pid: Int32) -> [Int] { listeningPorts[pid] ?? [] }
}

// MARK: - Details that `ps` does not give exactly

/// Exact start time and working directory of a process. Injected so tests never read the machine.
protocol ProcessDetailsReading {
    func startTime(_ pid: Int32) -> Date?
    func workingDirectory(_ pid: Int32) -> String?
    /// The program file it runs; its command line may hold only a name found on `PATH`.
    func executablePath(_ pid: Int32) -> String?
    /// Physical footprint in bytes: the "Memory" column of Activity Monitor.
    func memoryFootprint(_ pid: Int32) -> Int64?
    /// Paths of the files and folders it holds open; [] when they cannot be read.
    func openFiles(_ pid: Int32) -> [String]
}

extension ProcessDetailsReading {
    func memoryFootprint(_ pid: Int32) -> Int64? { nil }
    func executablePath(_ pid: Int32) -> String? { nil }
    func openFiles(_ pid: Int32) -> [String] { [] }
}

/// `proc_pidinfo` (no subprocess, no signal). Only works for the current user's processes, which are
/// the only ones read.
struct DarwinProcessDetails: ProcessDetailsReading {
    func startTime(_ pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }

    func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw -> String in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
            return String(cString: base)
        }
        return path.isEmpty ? nil : path
    }

    func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    func openFiles(_ pid: Int32) -> [String] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        // Room for a few more: it may open files between the two calls.
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard filled > 0 else { return [] }
        return fds.prefix(Int(filled) / stride).compactMap { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
            let path = withUnsafeBytes(of: &info.pvip.vip_path) { raw -> String in
                guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
                return String(cString: base)
            }
            return path.isEmpty ? nil : path
        }
    }

    func memoryFootprint(_ pid: Int32) -> Int64? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 && info.ri_phys_footprint > 0 ? Int64(clamping: info.ri_phys_footprint) : nil
    }
}

/// Answers nothing: the snapshot then uses `ps lstart` and has no working directories.
struct NoProcessDetails: ProcessDetailsReading {
    func startTime(_ pid: Int32) -> Date? { nil }
    func workingDirectory(_ pid: Int32) -> String? { nil }
}

// MARK: - Reader

/// Takes one snapshot: `ps`, then `lsof` and `pmset`, all with `LC_ALL=C` so their output does not
/// depend on the user's language. A command that fails leaves its part empty.
struct ProcessSnapshotReader {
    var runner: CommandRunning = ProcessRunner(timeout: 10)
    var details: ProcessDetailsReading = DarwinProcessDetails()
    var uid: UInt32 = getuid()
    /// `ps` runs with `TZ=UTC0` and is read in UTC, so a time zone change never shifts start times.
    var timeZone: TimeZone = TimeZone(identifier: "UTC")!
    var now: () -> Date = Date.init

    static let psPath = "/bin/ps"
    static let lsofPath = "/usr/sbin/lsof"
    static let pmsetPath = "/usr/bin/pmset"
    static let launchctlPath = "/bin/launchctl"
    static let psArgs = ["-axww", "-o", "pid=,ppid=,pgid=,uid=,lstart=,stat=,time=,rss=,tty=,args="]
    func lsofArgs() -> [String] { ["-nP", "-a", "-u", String(uid), "-iTCP", "-sTCP:LISTEN", "-F", "pn"] }
    static let pmsetArgs = ["-g", "assertions"]
    static let launchctlArgs = ["list"]

    static func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["LC_ALL"] = "C"
        env["TZ"] = "UTC0"
        return env
    }

    func read() -> ProcessSnapshot {
        let env = Self.environment()
        let takenAt = now()
        let ps = runner.run(Self.psPath, Self.psArgs, environment: env)
        var rows = ps.code == 0 ? ProcessSnapshotParser.parsePS(ps.out, uid: uid, timeZone: timeZone) : []
        for i in rows.indices {
            if let exact = details.startTime(rows[i].pid), abs(exact.timeIntervalSince(rows[i].start)) < 2 {
                rows[i].start = exact
            }
            rows[i].cwd = details.workingDirectory(rows[i].pid)
            // Under memory pressure most of a large process is compressed or swapped out: its resident
            // size alone can be a small part of what it holds.
            if let held = details.memoryFootprint(rows[i].pid) { rows[i].rssBytes = held }
        }
        let lsof = runner.run(Self.lsofPath, lsofArgs(), environment: env)
        // lsof exits 1 when nothing matches: that is an empty answer, not a failure.
        let ports = lsof.code == 0 || lsof.code == 1 ? ProcessSnapshotParser.parseLsof(lsof.out) : [:]
        let pmset = runner.run(Self.pmsetPath, Self.pmsetArgs, environment: env)
        let assertions = pmset.code == 0 ? ProcessSnapshotParser.parseAssertions(pmset.out) : []
        let launchctl = runner.run(Self.launchctlPath, Self.launchctlArgs, environment: env)
        let jobs = launchctl.code == 0 ? ProcessSnapshotParser.parseLaunchctlPIDs(launchctl.out) : []
        return ProcessSnapshot(takenAt: takenAt, uid: uid, processes: rows, listeningPorts: ports, sleepAssertions: assertions,
                               launchdJobPIDs: jobs)
    }
}

// MARK: - Parsers (pure)

enum ProcessSnapshotParser {
    /// `ps -axww -o pid=,ppid=,pgid=,uid=,lstart=,stat=,time=,rss=,tty=,args=` with `LC_ALL=C`:
    /// `  812     1   812   501 Sun Dec 20 09:05:01 2026     S      0:12.34  40960 ??  /usr/bin/thing -x`.
    /// Rows of other users are dropped. `rss` is in KiB; `tty` is `??` without a controlling terminal.
    static func parsePS(_ text: String, uid: UInt32, timeZone: TimeZone = .current) -> [RunningProcess] {
        let formatter = lstartFormatter(timeZone)
        var out: [RunningProcess] = []
        for raw in text.split(separator: "\n") {
            let (fields, rest) = splitFields(Substring(raw), count: 13)
            guard fields.count == 13,
                  let pid = Int32(fields[0]), let ppid = Int32(fields[1]), let pgid = Int32(fields[2]),
                  let rowUID = UInt32(fields[3]), rowUID == uid,
                  let start = formatter.date(from: fields[4...8].joined(separator: " ")),
                  let cpu = parseCPUTime(fields[10]), let rssKB = Int64(fields[11]) else { continue }
            out.append(RunningProcess(pid: pid, ppid: ppid, pgid: pgid, uid: rowUID, start: start, stat: fields[9],
                                      cpuTime: cpu, rssBytes: rssKB * 1024, args: withoutLeftovers(rest), cwd: nil,
                                      tty: fields[12] == "??" || fields[12] == "-" ? nil : fields[12]))
        }
        return out
    }

    /// A node process that renames itself (`node (vitest 3)`) overwrites its command line, and `ps` may
    /// then print what follows in memory, which can be its environment: only the name is kept.
    static func withoutLeftovers(_ args: String) -> String {
        guard args.hasPrefix("node ("), let end = args.firstIndex(of: ")") else { return args }
        return String(args[...end])
    }

    /// The first `count` whitespace-separated fields, and the rest of the line (trimmed) as one string.
    static func splitFields(_ line: Substring, count: Int) -> ([String], String) {
        var fields: [String] = []
        var i = line.startIndex
        while fields.count < count {
            while i < line.endIndex, line[i] == " " || line[i] == "\t" { i = line.index(after: i) }
            guard i < line.endIndex else { break }
            var j = i
            while j < line.endIndex, line[j] != " ", line[j] != "\t" { j = line.index(after: j) }
            fields.append(String(line[i..<j]))
            i = j
        }
        let rest = line[i...].trimmingCharacters(in: .whitespaces)
        return (fields, rest)
    }

    static func lstartFormatter(_ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f
    }

    /// `ps time`: `[[dd-]hh:]mm:ss[.ss]` (macOS prints minutes past 59, as in `123:45.67`).
    static func parseCPUTime(_ s: String) -> TimeInterval? {
        var days: Double = 0
        var rest = Substring(s)
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total: Double = 0
        for p in parts {
            guard let v = Double(p), v >= 0 else { return nil }
            total = total * 60 + v
        }
        return days * 86_400 + total
    }

    /// `launchctl list`: `PID<TAB>Status<TAB>Label`, PID `-` for a job that is not running.
    static func parseLaunchctlPIDs(_ text: String) -> Set<Int32> {
        var out = Set<Int32>()
        for raw in text.split(separator: "\n") {
            guard let first = raw.split(whereSeparator: { $0 == "\t" || $0 == " " }).first, let pid = Int32(first), pid > 0 else { continue }
            out.insert(pid)
        }
        return out
    }

    /// `lsof -F pn`: `p<pid>` then one `n<address>:<port>` per listening socket (`*:3000`,
    /// `127.0.0.1:5173`, `[::1]:8080`). Other field lines are ignored.
    static func parseLsof(_ text: String) -> [Int32: [Int]] {
        var out: [Int32: Set<Int>] = [:]
        var pid: Int32?
        for raw in text.split(separator: "\n") {
            guard let tag = raw.first else { continue }
            let value = raw.dropFirst()
            switch tag {
            case "p": pid = Int32(value)
            case "n":
                guard let pid, let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]),
                      port > 0 else { continue }
                out[pid, default: []].insert(port)
            default: continue
            }
        }
        return out.mapValues { $0.sorted() }
    }

    private static let assertionLine = try! NSRegularExpression(
        pattern: #"^\s*pid (\d+)\((.*?)\): \[0x[0-9A-Fa-f]+\] (?:(\d+):(\d{2}):(\d{2}) )?(\w+) named: "(.*)"\s*$"#)
    private static let createdForLine = try! NSRegularExpression(pattern: #"Created for PID: (\d+)"#)

    /// The "Listed by owning process" part of `pmset -g assertions`:
    /// `   pid 812(SomeApp): [0x00012345000abcde] 22:10:05 PreventUserIdleSystemSleep named: "Reason"`,
    /// optionally followed by an indented `Created for PID: 900.` line.
    static func parseAssertions(_ text: String) -> [SleepAssertion] {
        var out: [SleepAssertion] = []
        var inList = false
        var lastLineParsed = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("Listed by owning process") { inList = true; lastLineParsed = false; continue }
            guard inList else { continue }
            if !line.isEmpty, !line.hasPrefix(" "), !line.hasPrefix("\t") { inList = false; continue }
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let m = assertionLine.firstMatch(in: line, range: range) {
                func group(_ i: Int) -> String? {
                    let r = m.range(at: i)
                    return r.location == NSNotFound ? nil : ns.substring(with: r)
                }
                guard let pid = group(1).flatMap({ Int32($0) }), let type = group(6) else { continue }
                var age: TimeInterval?
                if let h = group(3).flatMap({ Double($0) }), let mi = group(4).flatMap({ Double($0) }),
                   let s = group(5).flatMap({ Double($0) }) {
                    age = h * 3600 + mi * 60 + s
                }
                out.append(SleepAssertion(pid: pid, processName: group(2) ?? "", type: type, name: group(7) ?? "",
                                          age: age, createdFor: nil))
                lastLineParsed = true
            } else if let m = createdForLine.firstMatch(in: line, range: range) {
                // Only for the assertion just above; never one further up.
                if lastLineParsed, let pid = Int32(ns.substring(with: m.range(at: 1))) { out[out.count - 1].createdFor = pid }
                lastLineParsed = false
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("pid ") {
                lastLineParsed = false
            }
        }
        return out
    }
}

// MARK: - Secrets in command lines

/// Masks secrets in a command line before it is shown, written to the history or exported
/// (SPEC §15.1): values after `--header`/`-H`, `Authorization`, `Bearer`, `--token`/`--password`-like
/// flags, `token=`/`key=`/`secret=`-like pairs (environment-style and URL queries), passwords in URLs
/// and well-known token shapes. Masking is idempotent and only ever hides more than needed, never less.
enum SecretMasker {
    static let placeholder = "***"

    private static let flagNames = "password|passwd|pass|token|access-token|auth-token|api-key|apikey|secret|client-secret|key|auth|bearer|credentials?"
    private static let keyWords = "token|secret|password|passwd|pwd|key|apikey|client[_-]?secret|auth|credentials?|session|cookie|signature|sig"

    // The whole header value: every word up to the next option or URL (ps drops the quotes).
    private static let headerRule = #"(?i)(?<![\w-])(--header|-H)(=|\s+)(\S+(?:\s+(?!-)(?!\S*://)\S+)*)"#
    // A prefix is allowed: --db-password, --githubToken, --api_key…
    private static let flagRule = #"(?i)(?<![\w-])(--[\w-]*?(?:"# + flagNames + #"))(=|\s+)(\S+)"#
    private static let jsonRule = #"(?i)("[\w.-]*(?:"# + keyWords + #")[\w.-]*"\s*:\s*)"[^"]*""#
    private static let pairRule = #"(?i)("# + keyWords + #")=([^\s&"']+)"#

    // No rule may begin with an open-ended run (`[\w.-]*`): on one long word, such as a base64 argument,
    // it is tried again from every character, which took minutes for 40 KB. A rule starts at what follows it.
    private static let ruleSources: [(String, String)] = [
        // https://user:password@host → https://user:***@host
        (#"(?i)([a-z0-9+.-]://[^\s/:@]+):[^\s/@]+@"#, "$1:***@"),
        // https://<token>@host (a long user name is a token)
        (#"(?i)([a-z0-9+.-]://)[^\s/:@]{12,}@"#, "$1***@"),
        // curl -u user:password
        (#"(?<![\w-])(-u|--user)(=|\s+)([^\s:]+):\S+"#, "$1$2$3:***"),
        // --header "Name: value" (ps drops the quotes, so the value may be the next word or two)
        (headerRule, "$1$2***"),
        // --token value, --password=value…
        (flagRule, "$1$2***"),
        // Authorization: Bearer value / Authorization: value
        (#"(?i)(Authorization(?::\s*|\s+|=)(?:Bearer|Basic|Token)\s+)[^\s"'&]+"#, "$1***"),
        (#"(?i)(Authorization(?::\s*|\s+|=))(?!(?:Bearer|Basic|Token)\s)[^\s"'&]+"#, "$1***"),
        (#"(?i)\b(Bearer)\s+[^\s"'&]+"#, "$1 ***"),
        // API_KEY=value, ?access_token=value&…
        (pairRule, "$1=***"),
        // {"apiKey":"value"}
        (jsonRule, "$1\"***\""),
        // Token shapes that are secrets on their own
        (#"\b(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|xox[abpr]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16})"#, "***"),
    ]

    private static let rules: [(NSRegularExpression, String)] = ruleSources.map { source in
        (try! NSRegularExpression(pattern: source.0), source.1)
    }

    static func mask(_ text: String) -> String {
        var s = text
        for (re, template) in rules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                            withTemplate: template)
        }
        // mysql -pSECRET (the password glued to -p)
        if ProcessTable.executableName(s).hasPrefix("mysql") {
            s = s.split(separator: " ", omittingEmptySubsequences: false).map { word in
                word.hasPrefix("-p") && word.count > 2 ? "-p" + placeholder : String(word)
            }.joined(separator: " ")
        }
        return s
    }
}
