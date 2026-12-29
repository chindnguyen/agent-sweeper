import Darwin
import Foundation

// MARK: - Process running

struct ShellResult: Equatable {
    var out: String
    var err: String
    var code: Int32
}

/// Runs an executable. Injected everywhere a process is started so tests can record or fake commands.
protocol CommandRunning {
    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult
}

/// Runs a real process, draining stdout and stderr together so neither pipe can fill up and block.
struct ProcessRunner: CommandRunning {
    /// Longest a command may run before it is stopped (it then counts as failed).
    var timeout: TimeInterval = 120

    /// `Process` raises an Objective-C exception for more than 4096 arguments. Swift cannot catch it, so
    /// the app would quit: such a command is not started and counts as failed.
    static let maxArguments = 4000

    /// `AGENT_SWEEPER_TRACE=1` (e.g. with `--scan-json`): every command and how long it took, on stderr.
    private static let trace = ProcessInfo.processInfo.environment["AGENT_SWEEPER_TRACE"] != nil

    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        // SPEC §4 invariant 19: signals go through kill(2) with one checked pid, never a command.
        if let why = Shell.forbiddenSignalCommandReason(executable, args) {
            return ShellResult(out: "", err: why, code: Shell.refusedCode)
        }
        guard args.count <= Self.maxArguments else {
            return ShellResult(out: "", err: "too many arguments (\(args.count))", code: -1)
        }
        guard Self.trace else { return execute(executable, args, environment: environment) }
        let start = Date()
        let r = execute(executable, args, environment: environment)
        let shown = args.filter { !$0.hasPrefix("-c") && !$0.contains("=") }.prefix(6).joined(separator: " ")
        FileHandle.standardError.write(Data(String(format: "TRACE %.3f %@ %@\n", Date().timeIntervalSince(start),
                                                    (executable as NSString).lastPathComponent, shown).utf8))
        return r
    }

    private func execute(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.environment = environment
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let exit = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exit.signal() }
        do { try p.run() } catch { return ShellResult(out: "", err: error.localizedDescription, code: -1) }
        let outHandle = out.fileHandleForReading, errHandle = err.fileHandleForReading
        defer { try? outHandle.close(); try? errHandle.close() }

        // A hung command (git on a network drive, a stuck lock) must not hang a scan or a clean. So
        // nothing here waits without a limit: a command may ignore SIGTERM or be stuck in the kernel,
        // and a program it left running may hold its pipes open long after it ended.
        // `DispatchTime`, not `Date`: time the Mac spends asleep does not count.
        let limit = Shell.timeLimit(executable, args, usual: timeout)
        var deadline = DispatchTime.now() + limit
        var output = PipeOutput(fd: outHandle.fileDescriptor), errors = PipeOutput(fd: errHandle.fileDescriptor)
        var exited = false, stopping = false, readAll = false
        while true {
            if !exited, exit.wait(timeout: .now()) == .success {
                exited = true
                if !stopping { deadline = min(deadline, DispatchTime.now() + Self.grace) }
            }
            if output.ended, errors.ended {
                readAll = true
                if exited || exit.wait(timeout: deadline) == .success { exited = true; break }
            }
            if DispatchTime.now() >= deadline {
                if exited || stopping { break }
                stopping = true
                p.terminate()
                deadline = .now() + Self.grace
                continue
            }
            // Once it has ended, all it wrote is in the pipes: nothing left to read means all of it was
            // read, even while another program still holds them open.
            if !PipeOutput.read(&output, &errors, wait: exited ? 0 : Self.tick), exited { readAll = true; break }
        }
        // `terminationStatus` raises an exception while the process runs: only read it after its end.
        if stopping || !exited || !readAll { return ShellResult(out: "", err: "timed out after \(Int(limit)) s", code: -2) }
        // Part of an output must never pass for all of it (`git status` with nothing in it is a clean folder).
        if output.failed || errors.failed { return ShellResult(out: "", err: "its output could not be read", code: -1) }
        return ShellResult(out: output.text, err: errors.text, code: p.terminationStatus)
    }

    /// How long a command gets to end once asked to stop, and its output to be read once it ended.
    static let grace: TimeInterval = 5
    /// How often a command whose pipes are quiet is checked, in milliseconds.
    private static let tick: Int32 = 100

    /// What came out of one of the command's pipes so far. Read with `poll`, because
    /// `readDataToEndOfFile` cannot be given up on, and raises an exception when a read fails.
    private struct PipeOutput {
        let fd: Int32
        var data = Data()
        var ended = false
        /// Ended by a read that failed: the rest is missing.
        var failed = false

        init(fd: Int32) { self.fd = fd }

        var text: String { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }

        /// Waits up to `wait` ms for either pipe, then reads what is there. False when there was nothing.
        static func read(_ a: inout PipeOutput, _ b: inout PipeOutput, wait: Int32) -> Bool {
            // `poll` skips a negative descriptor.
            var fds = [pollfd(fd: a.ended ? -1 : a.fd, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: b.ended ? -1 : b.fd, events: Int16(POLLIN), revents: 0)]
            let n = poll(&fds, 2, wait)
            // Not known: ask again, until the time is up.
            if n < 0 { usleep(1000); return true }
            if fds[0].revents != 0 { a.readOnce() }
            if fds[1].revents != 0 { b.readOnce() }
            return n > 0
        }

        private mutating func readOnce() {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                data.append(contentsOf: buffer[0..<n])
            } else if n == 0 {
                ended = true
            } else if errno != EINTR, errno != EAGAIN {
                ended = true
                failed = true
            }
        }
    }
}

// MARK: - Bounded parallelism

enum Parallel {
    /// How many items run at once. Each worktree / repo spawns several short `git` processes:
    /// all cores at once made a scan take over the machine (5–6 cores busy, ~1 min of system time).
    static let width = 4

    /// `transform` over `items`, at most `width` at a time, results in order.
    static func map<T, R>(_ items: [T], width: Int = Parallel.width, _ transform: (T) -> R) -> [R] {
        guard items.count > 1 else { return items.map(transform) }
        var results = [R?](repeating: nil, count: items.count)
        let lock = NSLock()
        let lanes = min(width, items.count)
        var next = 0
        DispatchQueue.concurrentPerform(iterations: lanes) { _ in
            while true {
                lock.lock(); let i = next; next += 1; lock.unlock()
                guard i < items.count else { return }
                let r = transform(items[i])
                lock.lock(); results[i] = r; lock.unlock()
            }
        }
        return results.map { $0! }
    }
}

// MARK: - Shell

enum Shell {
    static let gitPath: String = {
        for p in ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        where FileManager.default.isExecutableFile(atPath: p) { return p }
        return "/usr/bin/git"
    }()

    static let xcrunPath = "/usr/bin/xcrun"

    /// Exit code returned (without running anything) when a forbidden command is requested.
    static let refusedCode: Int32 = 126

    /// SPEC §4.5: GIT_OPTIONAL_LOCKS=0 keeps `status`/`diff` from rewriting the index, so scanning never
    /// changes a worktree's "last touched" signals; GIT_TERMINAL_PROMPT=0 makes git fail instead of
    /// waiting on a credential prompt that nobody can answer. Both are set on every git invocation.
    /// The caller's own `GIT_*` variables are dropped: started from a git hook or an agent's shell,
    /// `GIT_DIR` or `GIT_WORK_TREE` would point every command at another repo.
    static func gitEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_TERMINAL_PROMPT"] = "0"
        return env
    }

    /// Defense in depth for SPEC §4: the app never forces a worktree removal and never force-deletes a
    /// branch, whatever the caller asks for.
    static func forbiddenGitReason(_ args: [String]) -> String? {
        guard let sub = args.first else { return nil }
        let rest = Array(args.dropFirst())
        switch sub {
        case "worktree":
            if rest.first == "remove", rest.contains(where: { $0 == "--force" || $0 == "-f" || $0.hasPrefix("-ff") }) {
                return "git worktree remove --force is never allowed"
            }
        case "branch":
            if rest.contains(where: { $0 == "-D" || $0 == "--force" || $0 == "-f" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("D")) }) {
                return "git branch -D / --force is never allowed"
            }
        case "clean", "reset", "checkout", "push":
            return "git \(sub) is never run by Agent Sweeper"
        default: break
        }
        return nil
    }

    /// `git worktree remove` takes away the `.git` file first, then everything else: stopped halfway it leaves
    /// a folder git no longer knows, which cannot be removed that way again. A very large worktree, or one on
    /// a slow drive, gets an hour.
    static func timeLimit(_ executable: String, _ args: [String], usual: TimeInterval) -> TimeInterval {
        guard (executable as NSString).lastPathComponent == "git", let i = args.firstIndex(of: "worktree"),
              args.dropFirst(i + 1).first == "remove" else { return usual }
        return max(usual, 3600)
    }

    /// Runs `git -C dir args…`.
    @discardableResult
    static func git(_ args: [String], in dir: String, runner: CommandRunning = ProcessRunner(),
                    extraEnvironment: [String: String] = [:]) -> ShellResult {
        if let why = forbiddenGitReason(args) { return ShellResult(out: "", err: why, code: refusedCode) }
        return runner.run(gitPath, safeGitConfig + ["-C", dir] + args,
                          environment: gitEnvironment().merging(extraEnvironment) { $1 })
    }

    /// A repo's own `.git/config` (which an agent can write) must not make the app run programs:
    /// no fsmonitor hook, no hooks at all, no clean/smudge filters while comparing merges.
    static let safeGitConfig = ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                                "-c", "merge.renormalize=false"]

    /// Defense in depth: one simulator at a time, by UDID. `all` / `booted` / `unavailable` targets are
    /// never run, whatever the caller asks for, and `erase` only ever takes a single UDID.
    static func forbiddenSimctlReason(_ args: [String]) -> String? {
        guard let sub = args.first else { return nil }
        switch sub {
        case "shutdown", "delete", "boot":
            if args.dropFirst().contains(where: { ["all", "booted", "unavailable"].contains($0.lowercased()) }) {
                return "simctl \(sub) all/booted/unavailable is never allowed"
            }
        case "erase":
            guard args.count == 2, UUID(uuidString: args[1]) != nil else {
                return "simctl erase only runs on one simulator, by UDID"
            }
        default: break
        }
        return nil
    }

    /// Runs `xcrun simctl args…`.
    @discardableResult
    static func simctl(_ args: [String], runner: CommandRunning = ProcessRunner()) -> ShellResult {
        if let why = forbiddenSimctlReason(args) { return ShellResult(out: "", err: why, code: refusedCode) }
        return runner.run(xcrunPath, ["simctl"] + args, environment: ProcessInfo.processInfo.environment)
    }

    /// SPEC §4 invariant 19: `kill` (and so `kill -1` / `kill -9 -1`), `pkill` and `killall` are never
    /// run, whatever the arguments: the Executor signals one re-checked process with `kill(2)`.
    static func forbiddenSignalCommandReason(_ executable: String, _ args: [String] = []) -> String? {
        let signalCommands: Set<String> = ["kill", "pkill", "killall"]
        // Case-insensitive: APFS finds /bin/KILL too.
        let name = (executable as NSString).lastPathComponent.lowercased()
        if signalCommands.contains(name) { return "\(name) is never run by Agent Sweeper" }
        // Nor through a launcher or a shell (`env kill`, `sh -c "kill …"`): any word of any argument.
        let launchers: Set<String> = ["env", "xargs", "nohup", "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish"]
        guard launchers.contains(name) else { return nil }
        let words = args.flatMap { $0.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "/" }) }
            .map { (String($0) as NSString).lastPathComponent }
        return words.contains(where: { signalCommands.contains($0) }) ? "kill is never run by Agent Sweeper" : nil
    }

    static func lines(_ s: String) -> [String] {
        s.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
}
