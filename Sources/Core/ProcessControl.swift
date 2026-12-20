import Foundation
import Darwin

// MARK: - Stopping what agents left running (SPEC §15.3, §4 invariants 14–21)
//
// Signals go through `kill`/`killpg` (system calls, never a shell). Every stop is re-checked against a
// fresh snapshot right before it (same pid, start time and command line, still listed for the same
// reason) by the Executor, which is the only caller.

/// Sends signals and tells whether a process is still the one that was listed.
protocol ProcessSignaling {
    /// 0 on success, otherwise the `errno` of `kill(2)`.
    func signal(_ pid: Int32, _ sig: Int32) -> Int32
    /// 0 on success, otherwise the `errno` of `killpg(2)`.
    func signalGroup(_ pgid: Int32, _ sig: Int32) -> Int32
    /// Whether the process with this identity is still running (not gone, not a zombie, not a newer
    /// process that reused the pid). When that cannot be told, it answers true: a stop is never
    /// reported as done on a guess.
    func isRunning(_ identity: ProcessIdentity) -> Bool
    /// Read right before the signal: the pid is still this exact process (same start time to the
    /// millisecond, not a zombie) and still in group `pgid`. Closes the window between the re-check,
    /// which takes seconds, and `kill` (a pid reused in between is never signaled).
    func confirm(_ identity: ProcessIdentity, pgid: Int32) -> Bool
    /// Whether any process is still in group `pgid` (a group stop waits for every member).
    func groupHasMembers(_ pgid: Int32) -> Bool
}

struct SystemSignaler: ProcessSignaling {
    func signal(_ pid: Int32, _ sig: Int32) -> Int32 {
        // Never pid 0 (our own group), 1 (launchd) or a negative pid (a group, or every process).
        guard pid > 1 else { return EINVAL }
        return Darwin.kill(pid, sig) == 0 ? 0 : errno
    }

    func signalGroup(_ pgid: Int32, _ sig: Int32) -> Int32 {
        guard pgid > 1 else { return EINVAL }
        return killpg(pgid, sig) == 0 ? 0 : errno
    }

    func isRunning(_ identity: ProcessIdentity) -> Bool {
        guard let info = Self.info(identity.pid) else {
            // No answer: gone only when the system says there is no such process (signal 0 sends nothing).
            guard identity.pid > 1 else { return false }
            return Darwin.kill(identity.pid, 0) == 0 || errno != ESRCH
        }
        // SZOMB: it has exited, its parent has not collected it yet.
        if info.pbi_status == 5 { return false }
        return abs(Self.start(info).timeIntervalSince(identity.start)) < 1
    }

    func confirm(_ identity: ProcessIdentity, pgid: Int32) -> Bool {
        guard identity.pid > 1, let info = Self.info(identity.pid), info.pbi_status != 5 else { return false }
        return abs(Self.start(info).timeIntervalSince(identity.start)) < 0.001 && Int32(bitPattern: info.pbi_pgid) == pgid
    }

    func groupHasMembers(_ pgid: Int32) -> Bool {
        guard pgid > 1 else { return false }
        // Signal 0 sends nothing; EPERM still means a member exists.
        return killpg(pgid, 0) == 0 || errno != ESRCH
    }

    private static func info(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func start(_ info: proc_bsdinfo) -> Date {
        Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
    }
}

/// Dev build dry run: records the signals, sends none; every process "ends" at once.
final class DryRunSignaler: ProcessSignaling {
    private let lock = NSLock()
    private(set) var log: [String] = []

    func signal(_ pid: Int32, _ sig: Int32) -> Int32 { record("kill -\(sig) \(pid)"); return 0 }
    func signalGroup(_ pgid: Int32, _ sig: Int32) -> Int32 { record("killpg -\(sig) \(pgid)"); return 0 }
    func isRunning(_ identity: ProcessIdentity) -> Bool { false }
    func confirm(_ identity: ProcessIdentity, pgid: Int32) -> Bool { true }
    func groupHasMembers(_ pgid: Int32) -> Bool { false }

    private func record(_ s: String) { lock.lock(); log.append(s); lock.unlock() }
}

/// The process as it is right now, for the re-check before a stop (invariant 14).
enum ProcessRecheck {
    /// No process with that pid and start time.
    case gone
    /// The process now, how it is classified now (nil: no longer listed, so no longer a candidate),
    /// and the snapshot it comes from (for the ancestry and group checks).
    case current(process: RunningProcess, row: RunningItem?, snapshot: ProcessSnapshot)
    case unverifiable(String)
}

protocol ProcessRechecking {
    func recheck(_ identity: ProcessIdentity) -> ProcessRecheck
}

/// Takes a fresh snapshot and classifies it with what earlier snapshots showed (`ledger`), so a
/// spinning orphan must still meet every condition (§15.2 b) at the moment it is stopped.
struct SnapshotProcessRechecker: ProcessRechecking {
    var scanner: RunningScanner
    /// The app's live ledger, required: an empty one would miss that a session became active again.
    var ledger: () -> ActivityLedger

    func recheck(_ identity: ProcessIdentity) -> ProcessRecheck {
        let snap = scanner.snapshot()
        guard let p = snap.processes[identity.pid] else { return .gone }
        guard abs(p.start.timeIntervalSince(identity.start)) < 0.001 else { return .gone }
        let rows = RunningClassifier.classify(snap, ledger: ledger().recording(snap), transcripts: scanner.transcripts,
                                              settings: scanner.settings, context: scanner.context)
        return .current(process: p, row: rows.first { $0.identity == p.identity }, snapshot: snap)
    }
}

/// Docker for `dockerStop`: which of the listed containers still run, then `stop` through the same socket.
protocol DockerControlling {
    /// nil when Docker cannot be asked or its answer cannot be trusted.
    func stillRunning(_ ids: [String], socket: String) -> Set<String>?
    /// `docker -H unix://<socket> stop <ids>` through `runner` (the Executor's: a recorder in a dry run).
    func stop(_ ids: [String], socket: String, runner: CommandRunning) -> ShellResult
}

extension DockerSource: DockerControlling {
    func stop(_ ids: [String], socket: String, runner: CommandRunning) -> ShellResult {
        guard locator.isSocket(socket), let binary = locator.binary else {
            return ShellResult(out: "", err: L("Docker is not running"), code: Shell.refusedCode)
        }
        return Shell.docker(["stop"] + ids, binary: binary, socket: socket, runner: runner)
    }
}
