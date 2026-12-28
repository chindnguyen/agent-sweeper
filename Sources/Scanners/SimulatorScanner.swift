import Foundation

/// SPEC §5.2. Lists simulators with `xcrun simctl list devices -j` (read-only) and ties each one to a
/// repo through the bundle ids of the apps installed on it.
struct SimulatorScanner: Scanner {
    let category = Category.simulators

    struct Device: Equatable {
        var udid: String
        var name: String
        var deviceType: String
        var runtime: String
        var state: String
        var isAvailable: Bool
        var dataPath: String?
    }

    func scan(_ ctx: ScanContext) async -> [CleanItem] { await scanReport(ctx).items }

    func scanReport(_ ctx: ScanContext) async -> ScanReport {
        await offMain {
            let devices: [Device]
            switch Self.readDevices(ctx) {
            case .success(let d): devices = d
            case .failure(let why): return ScanReport(items: [], problem: why.why)
            }
            let typeNames = Self.deviceTypeNames(ctx)
            let runtimes = devices.contains { !$0.isAvailable } ? Self.installedRuntimes(ctx) : nil
            // One `ps` per scan, only when something is running.
            let table = devices.contains { $0.state == "Booted" } ? ProcessTable.read(runner: ctx.runner) : ProcessTable([])
            return ScanReport(items: devices.map { d in
                Self.item(d, typeNames: typeNames, ctx, usage: Self.usage(d, table: table, ctx), runtimes: runtimes)
            })
        }
    }

    struct ListFailure: Error { var why: String }

    /// `simctl list devices`, tried twice: CoreSimulator often fails once while it restarts or is busy.
    /// A failure is reported, never shown as "no simulators".
    static func readDevices(_ ctx: ScanContext, retryDelay: TimeInterval = 2) -> Result<[Device], ListFailure> {
        var last = ""
        for attempt in 0..<2 {
            if attempt > 0, retryDelay > 0 { Thread.sleep(forTimeInterval: retryDelay) }
            let r = Shell.simctl(["list", "devices", "-j"], runner: ctx.runner)
            let parsed = r.code == 0 ? parseDeviceList(r.out) : nil
            // CoreSimulator sometimes answers with an empty, well-formed list while simulators exist
            // (seen in practice): an empty list with device folders on disk is a failed read too.
            let onDisk = parsed?.isEmpty == true ? deviceFoldersOnDisk(ctx) : 0
            if let d = parsed, onDisk == 0 { return .success(d) }
            NSLog("Agent Sweeper: simctl list devices attempt %d: exit %d, %d bytes, %@ devices, %d on disk, stderr: %@",
                  attempt + 1, r.code, r.out.utf8.count, parsed.map { "\($0.count)" } ?? "unparsed", onDisk,
                  String((Shell.lines(r.err).first ?? "").prefix(200)))
            if onDisk > 0 {
                last = L("The simulator list came back empty, but \(onDisk) simulators are on disk")
                continue
            }
            let detail = (r.code == 0 ? "" : Shell.lines(r.err).first ?? "exit \(r.code)")
            last = detail.isEmpty ? L("Could not read the simulator list") : L("Could not read the simulator list: \(String(detail.prefix(160)))")
        }
        return .failure(ListFailure(why: last))
    }

    /// Simulators CoreSimulator keeps on disk (a folder with `device.plist` per device).
    static func deviceFoldersOnDisk(_ ctx: ScanContext) -> Int {
        let root = ctx.path("Library/Developer/CoreSimulator/Devices")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        // A device CoreSimulator would list: its device.plist names this same UDID.
        return names.filter { n in
            UUID(uuidString: n) != nil
                && (ScanUtil.plist(root + "/" + n + "/device.plist")?["UDID"] as? String)?.uppercased() == n.uppercased()
        }.count
    }

    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult {
        let udid = item.id
        let r = Shell.simctl(["list", "devices", "-j"], runner: ctx.runner)
        guard r.code == 0 else { return .unverifiable(L("simctl failed: \(r.err)")) }
        // Output that is not a device list (empty, cut short) says nothing about this device: only a
        // well-formed list without it means it is gone.
        guard let devices = Self.parseDeviceList(r.out) else {
            return .unverifiable(L("Could not read the simulator list"))
        }
        guard let d = devices.first(where: { $0.udid == udid }) else { return .gone }
        return .current(Self.item(d, typeNames: Self.deviceTypeNames(ctx), ctx,
                                  runtimes: d.isAvailable ? nil : Self.installedRuntimes(ctx)))
    }

    // MARK: simctl

    static func listDevices(_ ctx: ScanContext) -> [Device] {
        let r = Shell.simctl(["list", "devices", "-j"], runner: ctx.runner)
        return r.code == 0 ? parseDevices(r.out) : []
    }

    static func parseDevices(_ json: String) -> [Device] { parseDeviceList(json) ?? [] }

    /// nil when `json` is not a `simctl list devices -j` document.
    static func parseDeviceList(_ json: String) -> [Device]? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let byRuntime = obj["devices"] as? [String: [[String: Any]]] else { return nil }
        var out: [Device] = []
        for (runtime, list) in byRuntime {
            for d in list {
                guard let udid = d["udid"] as? String else { continue }
                out.append(Device(udid: udid, name: d["name"] as? String ?? udid,
                                  deviceType: d["deviceTypeIdentifier"] as? String ?? "",
                                  runtime: runtime, state: d["state"] as? String ?? "",
                                  isAvailable: d["isAvailable"] as? Bool ?? true,
                                  dataPath: d["dataPath"] as? String))
            }
        }
        return out.sorted { ($0.name, $0.udid) < ($1.name, $1.udid) }
    }

    /// Identifiers of every runtime simctl knows, available or not (`simctl list runtimes -j`); nil when
    /// simctl fails or names none. A device whose runtime is still listed is only unavailable for now (e.g. the
    /// runtime disk image is not mounted yet after login or during an Xcode update), not removed.
    static func installedRuntimes(_ ctx: ScanContext) -> Set<String>? {
        let r = Shell.simctl(["list", "runtimes", "-j"], runner: ctx.runner)
        guard r.code == 0, let obj = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
              let list = obj["runtimes"] as? [[String: Any]] else { return nil }
        // CoreSimulator sometimes answers with an empty, well-formed list (see `readDevices`): that must not
        // turn every simulator into one whose runtime was removed.
        let ids = Set(list.compactMap { $0["identifier"] as? String })
        return ids.isEmpty ? nil : ids
    }

    /// deviceTypeIdentifier → Xcode's name for it (`iPhone 17 Pro`).
    static func deviceTypeNames(_ ctx: ScanContext) -> [String: String] {
        let r = Shell.simctl(["list", "devicetypes", "-j"], runner: ctx.runner)
        guard r.code == 0, let obj = try? JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any],
              let list = obj["devicetypes"] as? [[String: Any]] else { return [:] }
        var m: [String: String] = [:]
        for t in list { if let id = t["identifier"] as? String, let n = t["name"] as? String { m[id] = n } }
        return m
    }

    /// Default name when simctl does not know the device type any more (runtime removed):
    /// `com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro` → `iPhone 17 Pro`.
    static func defaultName(for deviceType: String, typeNames: [String: String]) -> String {
        if let n = typeNames[deviceType] { return n }
        let last = deviceType.split(separator: ".").last.map(String.init) ?? deviceType
        return last.replacingOccurrences(of: "-", with: " ")
    }

    // MARK: Installed apps

    struct InstalledApp: Equatable {
        var bundleID: String
        var name: String
        /// When this copy was installed (the .app bundle's mtime): the latest build wins the repo.
        var installedAt: Date? = nil
    }

    /// Apps installed on the device, read from its data folder (works whether it is booted or not,
    /// unlike `simctl listapps`). `com.apple.*` is skipped.
    static func installedApps(deviceDir: String) -> [InstalledApp] {
        let base = deviceDir + "/data/Containers/Bundle/Application"
        var out: [InstalledApp] = []
        for container in ScanUtil.list(base) {
            let cdir = base + "/" + container
            for n in ScanUtil.list(cdir) where n.hasSuffix(".app") {
                guard let p = ScanUtil.plist(cdir + "/" + n + "/Info.plist"),
                      let id = p["CFBundleIdentifier"] as? String, !id.hasPrefix("com.apple.") else { continue }
                let name = (p["CFBundleDisplayName"] as? String) ?? (p["CFBundleName"] as? String)
                    ?? String(n.dropLast(4))
                out.append(InstalledApp(bundleID: id, name: name, installedAt: FS.mtime(cdir + "/" + n)))
            }
        }
        return out.sorted { $0.bundleID < $1.bundleID }
    }

    /// When the device was last used for work: the newest app install (Xcode reinstalls the app on
    /// every Run and test), else the `data` folder. The `data` mtime alone is not a use: Xcode and
    /// runtime updates touch every device at once (on one Mac, 20 devices at the same second).
    static func lastUsed(deviceDir dir: String, apps: [InstalledApp]) -> Date? {
        apps.compactMap(\.installedAt).max() ?? FS.mtime(dir + "/data") ?? FS.mtime(dir)
    }

    /// The repo whose declared bundle id is the app's id or a prefix of it (`vn.x.app` owns
    /// `vn.x.app.uitests.xctrunner`). With apps of several repos on one device, the repo of the most
    /// recently installed app wins (the project that used it last); for the same app, the longest id.
    static func repo(for apps: [InstalledApp], index: RepoIndex) -> RepoInfo? {
        var best: (repo: RepoInfo, when: Date, len: Int)?
        for app in apps {
            let when = app.installedAt ?? .distantPast
            for repo in index.repos {
                for id in repo.bundleIDs where app.bundleID == id || app.bundleID.hasPrefix(id + ".") {
                    if let b = best, when < b.when || (when == b.when && id.count <= b.len) { continue }
                    best = (repo, when, id.count)
                }
            }
        }
        return best?.repo
    }

    // MARK: Who is using it

    /// Clients and running apps of a Booted device; `booted: false` otherwise.
    static func usage(_ d: Device, table: ProcessTable, _ ctx: ScanContext) -> SimulatorUsage {
        table.usage(udid: d.udid, booted: d.state == "Booted") { appPath in
            guard let p = ScanUtil.plist(appPath + "/Info.plist") else { return nil }
            let id = p["CFBundleIdentifier"] as? String
            let name = (p["CFBundleDisplayName"] as? String) ?? (p["CFBundleName"] as? String) ?? ProcessTable.appName(appPath)
            let repo = id.flatMap { Self.repo(for: [InstalledApp(bundleID: $0, name: name)], index: ctx.repoIndex)?.path }
            return SimulatorRunningApp(name: name, bundleID: id, repoPath: repo)
        }
    }

    // MARK: Classification

    static func deviceDir(_ d: Device, _ ctx: ScanContext) -> String {
        if let dp = d.dataPath, dp.hasSuffix("/data") { return String(dp.dropLast(5)) }
        return ctx.path("Library/Developer/CoreSimulator/Devices/" + d.udid)
    }

    /// `usage` nil (re-checks) = only the running state, no process scan.
    /// `runtimes`: installed runtime identifiers (see `installedRuntimes`); nil = unknown.
    static func item(_ d: Device, typeNames: [String: String], _ ctx: ScanContext, usage: SimulatorUsage? = nil,
                     runtimes: Set<String>? = nil) -> CleanItem {
        let dir = deviceDir(d, ctx)
        let apps = installedApps(deviceDir: dir)
        let used = Self.lastUsed(deviceDir: dir, apps: apps)
        let repo = repo(for: apps, index: ctx.repoIndex)
        let defaultName = defaultName(for: d.deviceType, typeNames: typeNames)
        let customName = d.name != defaultName
        let runtime = runtimeName(d.runtime)
        // Visible apps: test runners are noise in the reason.
        let shown = apps.filter { !$0.bundleID.hasSuffix(".xctrunner") }
        let appNames = Array(Set(shown.map(\.name))).sorted()
        let installed = appNames.isEmpty ? "" : L(" · installed \(appNames.joined(separator: ", "))")

        let safety: Safety
        let reason: String
        if d.state == "Booted" {
            safety = .keep; reason = L("Running")
        } else if !d.isAvailable, let runtimes, !runtimes.contains(d.runtime) {
            // Safe only when the runtime is really gone, not when it is merely unavailable right now.
            safety = .safe; reason = L("Runtime removed (\(runtime))")
        } else if !d.isAvailable {
            safety = .review; reason = L("Runtime not available right now (\(runtime))") + installed
        } else if customName {
            safety = .review
            reason = L("Task-style name, likely made by an agent") + installed
        } else if ctx.isStale(used, days: ctx.staleDays) {
            // Xcode's own device, unused past "Treat as old when unused for": chosen by hand only
            // (review never cleans automatically). Deleting it keeps the iOS runtime; a new one is a
            // few seconds away in Xcode.
            safety = .review
            reason = L("Xcode default device, not used for \(ctx.staleDays)+ days") + installed
        } else {
            // SPEC §5.2: an Xcode default name within the threshold is `keep`, even when a repo's app
            // is installed on it.
            safety = .keep; reason = L("Xcode default device") + installed
        }
        var info = usage ?? SimulatorUsage(booted: d.state == "Booted")
        info.state = d.state
        info.runtime = runtime
        info.isAvailable = d.isAvailable
        info.installed = appNames
        return CleanItem(id: d.udid, category: .simulators, title: d.name, path: dir, repoPath: repo?.path,
                         safety: safety, reason: reason, bytes: nil,
                         lastUsed: used,
                         action: safety == .keep ? nil : .simctlDelete(udid: d.udid),
                         simulator: info)
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-26-1` → `iOS 26.1` (the platform, then the version
    /// with dots). An identifier of another shape is returned from its last part, unchanged.
    static func runtimeName(_ identifier: String) -> String {
        let last = identifier.split(separator: ".").last.map(String.init) ?? identifier
        let parts = last.split(separator: "-").map(String.init)
        guard parts.count >= 2, parts.dropFirst().allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
            return last
        }
        return parts[0] + " " + parts.dropFirst().joined(separator: ".")
    }
}
