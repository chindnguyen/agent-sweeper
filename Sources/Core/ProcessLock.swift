import Foundation

/// A lock shared by every running copy of the app (learned from egoist/gostash): `flock` on a file in
/// Application Support, taken without waiting. Two copies (an old one still open, a second install)
/// never run an automatic clean at the same time; the one that finds it held skips its run. The app's
/// own Clean button and the `agent-sweeper` command take the same lock.
enum ProcessLock {
    static var autoCleanURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AgentSweeper.autoclean.lock")
    }

    /// Runs `body` while holding the lock at `url`; nil (and `body` not run) if another process holds it.
    /// If the lock file cannot be opened at all, `body` runs: the lock is an extra guard, not a gate.
    static func tryRun<T>(at url: URL, _ body: () -> T) -> T? {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { return body() }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    enum Failure: Error, Equatable {
        /// Someone else is cleaning.
        case busy
        /// The lock file cannot be opened.
        case unavailable
    }

    /// As `tryRun`, but `body` never runs without the lock.
    static func runExclusively<T>(at url: URL, _ body: () throws -> T) throws -> T {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw errno == EWOULDBLOCK ? Failure.busy : Failure.unavailable }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
