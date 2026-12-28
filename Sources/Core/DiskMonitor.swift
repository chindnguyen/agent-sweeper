import Foundation
import AppKit

// MARK: - Disk space alerts (SPEC §9)
//
// Every 15 minutes and on wake, read the free space of the watched volumes
// (free right now, as Disk Utility shows it: `VolumeSpace`), color the menu bar icon by the worst level, and
// notify when a volume *crosses* a threshold. A volume is not notified again for the same level
// until it climbs back above that threshold + 2 GB.

enum DiskLevel: Int, Codable, Comparable {
    case normal, warning, critical
    static func < (a: DiskLevel, b: DiskLevel) -> Bool { a.rawValue < b.rawValue }

    static func of(freeBytes: Int64, warnGB: Int, criticalGB: Int) -> DiskLevel {
        let gb = DiskAlertTracker.gb
        if freeBytes < Int64(criticalGB) * gb { return .critical }
        if freeBytes < Int64(warnGB) * gb { return .warning }
        return .normal
    }
}

/// One watched volume, read just now.
/// Space of one volume. `free` is the space free right now, as Disk Utility and `df` show it;
/// `purgeable` is what macOS can free on its own when space runs short (system caches, local
/// snapshots), the difference Finder adds to its "Available". Thresholds and warnings use `free`.
enum VolumeSpace {
    struct Reading: Equatable {
        var name: String
        var total: Int64?
        var free: Int64
        var purgeable: Int64
    }

    static func read(_ mount: String) -> Reading? {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: mount).resourceValues(forKeys: keys) else { return nil }
        let important = v.volumeAvailableCapacityForImportantUsage
        guard let free = v.volumeAvailableCapacity.map(Int64.init) ?? important else { return nil }
        let name = v.volumeName ?? (mount == "/" ? "Macintosh HD" : (mount as NSString).lastPathComponent)
        return Reading(name: name, total: v.volumeTotalCapacity.map(Int64.init), free: free,
                       purgeable: max(0, (important ?? free) - free))
    }
}

struct VolumeReading: Equatable {
    /// Mount point ("/" or "/Volumes/External").
    var mount: String
    var name: String
    var freeBytes: Int64
    var totalBytes: Int64?
}

/// A volume crossed into `level`.
struct DiskAlertEvent: Equatable {
    var level: DiskLevel
    var mount: String
    var volume: String
    var freeBytes: Int64
    var thresholdGB: Int
}

/// Which level each volume was last notified for (the cooldown of SPEC §9).
struct DiskAlertTracker: Codable, Equatable {
    static let gb: Int64 = 1_000_000_000
    /// A notified level re-arms only once free space is this far above its threshold.
    static let rearmMarginGB: Int64 = 2

    private(set) var notified: [String: DiskLevel] = [:]

    /// Returns the event to notify, if `reading` crosses into a level not notified yet.
    mutating func update(_ reading: VolumeReading, warnGB: Int, criticalGB: Int) -> DiskAlertEvent? {
        let level = DiskLevel.of(freeBytes: reading.freeBytes, warnGB: warnGB, criticalGB: criticalGB)
        var current = notified[reading.mount] ?? .normal
        // Re-arm with hysteresis: back above threshold + 2 GB.
        if current == .critical, reading.freeBytes >= (Int64(criticalGB) + Self.rearmMarginGB) * Self.gb {
            current = .warning
        }
        if current == .warning, reading.freeBytes >= (Int64(warnGB) + Self.rearmMarginGB) * Self.gb {
            current = .normal
        }
        defer { notified[reading.mount] = current }
        guard level > current else { return nil }
        current = level
        return DiskAlertEvent(level: level, mount: reading.mount, volume: reading.name, freeBytes: reading.freeBytes,
                              thresholdGB: level == .critical ? criticalGB : warnGB)
    }
}

/// Reads the watched volumes on a timer and on wake. Pure enough to test: `check()` is synchronous
/// and the clock, volume reader and timer source are injected.
@MainActor
final class DiskMonitor: ObservableObject {
    static let interval: TimeInterval = 15 * 60

    let settings: AppSettings
    /// Reads one mount point; nil when it is not mounted.
    var read: (String) -> VolumeReading?
    /// Called for each threshold crossing (the app posts a notification).
    var onEvent: (DiskAlertEvent) -> Void = { _ in }
    /// Called after every check with the readings (the app evaluates auto clean).
    var onChecked: ([VolumeReading]) -> Void = { _ in }

    @Published private(set) var readings: [VolumeReading] = []
    @Published private(set) var lastCheck: Date?
    private(set) var tracker = DiskAlertTracker()
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?

    init(settings: AppSettings, read: @escaping (String) -> VolumeReading? = DiskMonitor.readVolume) {
        self.settings = settings
        self.read = read
    }

    /// `alerts.volumes`, or the default: startup volume + volumes holding project folders.
    var watchedMounts: [String] {
        let stored = settings.alertsVolumes
        if !stored.isEmpty { return stored }
        var mounts = ["/"]
        for f in settings.projectFolders {
            let m = SettingsModel.mountPoint(of: f.path)
            if !mounts.contains(m) { mounts.append(m) }
        }
        return mounts
    }

    /// Worst level among the watched volumes; `.normal` when alerts are off.
    var level: DiskLevel {
        guard settings.alertsEnabled else { return .normal }
        return readings.map { DiskLevel.of(freeBytes: $0.freeBytes, warnGB: settings.alertsWarnBelowGB,
                                           criticalGB: settings.alertsCriticalBelowGB) }.max() ?? .normal
    }

    /// The volume behind `level` (lowest free space among those at that level).
    var worst: VolumeReading? {
        readings.min { $0.freeBytes < $1.freeBytes }
    }

    /// The readings a low-space automatic run can do something about: the volume of the home folder, where
    /// the caches are, and those that hold an item the run would clean. Filling up another drive is no
    /// reason to clean this one.
    nonisolated static func cleanable(_ readings: [VolumeReading], home: String, itemPaths: [String]) -> [VolumeReading] {
        let mounts = Set(([home] + itemPaths).map(SettingsModel.mountPoint(of:)))
        return readings.filter { mounts.contains($0.mount) }
    }

    func start() {
        stop()
        check()
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        wakeObserver = nil
    }

    var isRunning: Bool { timer != nil }

    /// Reads every watched volume now and notifies threshold crossings.
    func check(now: Date = Date()) {
        let r = watchedMounts.compactMap(read)
        readings = r
        lastCheck = now
        if settings.alertsEnabled {
            for reading in r {
                if let e = tracker.update(reading, warnGB: settings.alertsWarnBelowGB, criticalGB: settings.alertsCriticalBelowGB) {
                    onEvent(e)
                }
            }
        }
        onChecked(r)
    }

    /// Re-reads the volumes for display only (menu opened): no alerts, no auto-clean evaluation.
    /// Without it the menu showed the reading of the last 15-minute check (9 GB while 28 GB was free).
    func refreshReadings() {
        let r = watchedMounts.compactMap(read)
        guard !r.isEmpty else { return }
        // Publishing redraws the menu: only when the change can be seen (≥ 50 MB on some volume).
        let visible = r.count != readings.count || zip(r, readings).contains {
            $0.mount != $1.mount || abs($0.freeBytes - $1.freeBytes) >= 50_000_000
        }
        if visible { readings = r }
    }

    nonisolated static func readVolume(_ mount: String) -> VolumeReading? {
        guard let r = VolumeSpace.read(mount) else { return nil }
        return VolumeReading(mount: mount, name: r.name, freeBytes: r.free, totalBytes: r.total)
    }
}
