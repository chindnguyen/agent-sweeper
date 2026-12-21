import Foundation

/// Which build is running and where it may write. The Debug configuration is a separate app
/// (bundle id `….dev`, Info.plist `AgentSweeperEnvironment = dev`) so it never shares UserDefaults,
/// data files, notification permission, Login Item or TCC grants with the installed production app.
///
/// The dev build runs in dry-run mode: the Executor still checks everything (allowlist, re-check,
/// symlinks) but only records what it would do. Real actions need both
/// `AGENT_SWEEPER_ALLOW_REAL_ACTIONS=1` and a fake HOME (`AGENT_SWEEPER_HOME`) that is not the real one;
/// even then every action is confined to that fake HOME and simulators are never deleted.
struct AppEnvironment: Equatable {
    enum Mode: String, Equatable { case production, dev }

    /// Info.plist key, filled from the `AGENT_SWEEPER_ENVIRONMENT` build setting.
    static let infoKey = "AgentSweeperEnvironment"
    static let allowRealActionsKey = "AGENT_SWEEPER_ALLOW_REAL_ACTIONS"
    static let homeKey = "AGENT_SWEEPER_HOME"   // same key as ScanContext.homeOverrideKey
    static let productionBundleID = "app.chind.AgentSweeper"

    /// Whether the Executor may change anything on disk.
    enum ActionGate: Equatable {
        /// Production: real actions, policy as configured.
        case real
        /// Dev with both switches on: real actions, confined to this (fake) HOME.
        case confined(home: String)
        /// Dev default: record what would be done, change nothing.
        case dryRun(reason: String)

        var isDryRun: Bool { if case .dryRun = self { return true } else { return false } }
    }

    let bundleID: String
    let mode: Mode
    /// The user's real home (from the passwd database, not `$HOME`).
    let realHome: String
    let environment: [String: String]
    /// `~/Library/Application Support` of the real home (injectable for tests).
    let applicationSupport: URL

    var isDev: Bool { mode == .dev }

    init(bundleID: String?, info: [String: Any], environment: [String: String],
         realHome: String = AppEnvironment.passwdHome(),
         applicationSupport: URL? = nil) {
        let id = (bundleID?.isEmpty == false ? bundleID : nil) ?? Self.productionBundleID
        self.bundleID = id
        let declared = (info[Self.infoKey] as? String).flatMap(Mode.init(rawValue:))
        // A `.dev` bundle id is dev even if the Info.plist key went missing; never the other way round.
        self.mode = id.hasSuffix(".dev") ? .dev : (declared ?? .production)
        self.realHome = realHome
        self.environment = environment
        self.applicationSupport = applicationSupport
            ?? URL(fileURLWithPath: realHome).appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// The running app.
    static let current = AppEnvironment(bundleID: Bundle.main.bundleIdentifier,
                                        info: Bundle.main.infoDictionary ?? [:],
                                        environment: ProcessInfo.processInfo.environment)

    static func passwdHome() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    // MARK: Data

    /// Everything the app writes itself (history, caches, logs) lives here: one folder per bundle id.
    var dataDirectory: URL { applicationSupport.appendingPathComponent(bundleID, isDirectory: true) }

    var historyStore: HistoryStore { HistoryStore(directory: dataDirectory) }

    /// UserDefaults domain of this build (`.standard` is already per bundle id).
    var defaultsDomain: String { bundleID }

    // MARK: Home & actions

    /// The fake HOME from `AGENT_SWEEPER_HOME` when it is an absolute path, else nil. Dev build only:
    /// the installed app always works in the real HOME, whatever its environment says.
    var fakeHome: String? {
        guard isDev, let h = environment[Self.homeKey], h.hasPrefix("/") else { return nil }
        return h
    }

    /// HOME the scanners and the Executor work in.
    var home: String { fakeHome ?? realHome }

    var actionGate: ActionGate {
        guard isDev else { return .real }
        guard environment[Self.allowRealActionsKey] == "1" else {
            return .dryRun(reason: "dev build: dry run (set \(Self.allowRealActionsKey)=1 and \(Self.homeKey) to act)")
        }
        guard let fake = fakeHome else {
            return .dryRun(reason: "\(Self.allowRealActionsKey)=1 needs \(Self.homeKey) set to a fake HOME")
        }
        if let why = Self.unsafeFakeHomeReason(fake, realHome: realHome) { return .dryRun(reason: why) }
        return .confined(home: FS.resolvedOrSelf(fake))
    }

    /// Why `fake` cannot stand in for HOME, or nil when it is a separate existing folder.
    static func unsafeFakeHomeReason(_ fake: String, realHome: String) -> String? {
        let f = FS.resolvedOrSelf((fake as NSString).standardizingPath)
        let r = FS.resolvedOrSelf((realHome as NSString).standardizingPath)
        guard FS.isDirectory(f) else { return "fake HOME \(fake) is not a folder" }
        if f == r { return "fake HOME is the real HOME" }
        // "/" or "/Users" would put the real HOME inside the allowed area.
        if r.hasPrefix(f.hasSuffix("/") ? f : f + "/") { return "fake HOME \(fake) contains the real HOME" }
        if f == "/" { return "fake HOME cannot be /" }
        return nil
    }

    /// Automatic cleaning never runs in the dev build.
    var autoCleanAllowed: Bool { !isDev }

    /// Login Item registration (SMAppService) is skipped in the dev build.
    var loginItemAllowed: Bool { !isDev }

    /// Window/menu titles get a " Dev" suffix in the dev build.
    func title(_ base: String) -> String { isDev ? base + " Dev" : base }
}

// MARK: - Dry run

/// Records file operations instead of performing them (dev build dry run).
final class DryRunFileOps: FileOperating {
    private let lock = NSLock()
    private(set) var log: [String] = []

    func trash(_ path: String) throws -> String? {
        lock.lock(); log.append("trash \(path)"); lock.unlock()
        return nil
    }

    func remove(_ path: String) throws {
        lock.lock(); log.append("remove \(path)"); lock.unlock()
    }

    func removeEmptyDirectory(_ path: String) throws {
        lock.lock(); log.append("rmdir \(path)"); lock.unlock()
    }
}

/// Records commands instead of running them (dev build dry run): git and simctl calls from the
/// Executor all report success without starting a process.
final class DryRunCommandRunner: CommandRunning {
    private let lock = NSLock()
    private(set) var log: [String] = []

    func run(_ executable: String, _ args: [String], environment: [String: String]) -> ShellResult {
        lock.lock(); log.append(([executable] + args).joined(separator: " ")); lock.unlock()
        return ShellResult(out: "", err: "", code: 0)
    }
}

extension AppEnvironment.ActionGate {
    var isConfined: Bool { if case .confined = self { return true } else { return false } }
}
