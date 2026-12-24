import Foundation

// MARK: - Notifications (screen 7)
//
// What the app tells macOS to show. `UserNotifier` (App target) posts these through
// `UNUserNotificationCenter`; tests use a recorder; snapshots draw them with `NotificationCard`.

/// Kinds, each a `UNNotificationCategory` with its own buttons.
enum NotificationKind: String, CaseIterable {
    case autoCleanPending = "autoclean.pending"
    case diskWarning = "disk.warning"
    case diskCritical = "disk.critical"
    case autoCleanDone = "autoclean.done"
    /// A newer version was found and not downloaded (automatic install is off).
    case updateAvailable = "update.available"
    /// A newer version was downloaded and verified: it installs on quit, or now from the button.
    case updateReady = "update.ready"
    /// Growth watching (SPEC §9.2): an item or category grew fast, or a new item is already large.
    case growth = "growth.item"
    /// A drive lost free space fast.
    case growthDrop = "growth.drop"
    /// A new big file.
    case growthFile = "growth.file"
    /// The weekly summary (off by default).
    case growthWeekly = "growth.weekly"
    /// Battery mode (SPEC §15.5): what agents left running is still going on battery.
    case batteryRunning = "battery.running"
    /// Processes an agent started hold a large part of the memory (SPEC §15.5a).
    case memoryHeavy = "memory.heavy"
}

/// Button identifiers (`UNNotificationAction.identifier`), handled by the AppDelegate.
enum NotificationActionID: String {
    /// "Cancel this time": cancel the pending automatic run.
    case cancelAutoClean = "cancel-autoclean"
    /// "Preview": open the window with the items the run would clean.
    case preview
    /// "Clean 30.2 GB": open the window with the safe-clean sheet (the user still confirms).
    case cleanSafe = "clean-safe"
    /// "View details" / "Open Agent Sweeper".
    case open
    /// "View history".
    case history
    /// "Install Update": install the downloaded update now and relaunch.
    case installUpdate = "install-update"
    /// "View Update": Sparkle's window with the release notes and its buttons.
    case viewUpdate = "view-update"
    /// "Xem": the item's page, scrolled to it, its detail open.
    case growthView = "growth-view"
    /// "Ignore this item": no growth notice for that item for 30 days.
    case growthIgnore = "growth-ignore"
    /// "Show in Finder" (a big file).
    case revealFile = "reveal-file"
    /// "Review…": the Running page in `info["page"]`, else the category in `info["category"]`, else the Overview.
    case reviewRunning = "review-running"
}

struct AppNotification: Equatable {
    struct Action: Equatable {
        var id: NotificationActionID
        var title: String
        /// Drawn as the filled button in the card (design only; macOS draws its own).
        var prominent = false
    }

    /// Notification identifier: a new post with the same id replaces the old one.
    var id: String
    var kind: NotificationKind
    var title: String
    var body: String
    var actions: [Action]
    /// What the buttons act on (`UNNotificationContent.userInfo`): item id, category, path, mute key.
    var info: [String: String] = [:]

    /// The dev build says so in every title ("Dev · …"), so it is never mistaken for the installed app.
    static func devTitle(_ title: String, _ env: AppEnvironment) -> String {
        env.isDev ? "Dev · " + title : title
    }

    // MARK: Builders

    static func autoCleanPending(plan: AutoCleanPlan, seconds: Int, environment env: AppEnvironment) -> AppNotification {
        let tail: String
        if plan.onlyCaches {
            tail = L("All deleted outright and rebuilt on demand.")
        } else if plan.onlyCachesAndTrash {
            tail = plan.items.contains { $0.action?.kind == .delete }
                ? L("Caches are deleted and rebuilt on demand; old screenshots go to the Trash.")
                : L("Old screenshots go to the Trash.")
        } else {
            tail = L("Includes items that cannot be restored.")
        }
        return AppNotification(
            id: AutoCleanRun.pendingID, kind: .autoCleanPending,
            title: devTitle(L("Cleaning \(Fmt.bytes(plan.bytes)) in \(seconds) seconds"), env),
            body: plan.summary + ". " + tail,
            actions: [Action(id: .cancelAutoClean, title: L("Cancel this time"), prominent: true),
                      Action(id: .preview, title: L("Preview"))])
    }

    static func autoCleanDone(plan: AutoCleanPlan, bytes: Int64, attempted: Int, dryRun: Bool,
                              free: (name: String, bytes: Int64)?, environment env: AppEnvironment) -> AppNotification {
        let title: String
        if dryRun {
            title = L("Dry run: would have cleaned \(Fmt.bytes(bytes))")
        } else if plan.items.isEmpty {
            title = L("Automatic cleaning skipped every item")
        } else {
            title = L("Cleaned \(Fmt.bytes(bytes)) automatically")
        }
        var body = plan.items.isEmpty ? L("Every item changed since the scan and was kept.") : plan.summary + "."
        let skipped = attempted - plan.items.count
        if skipped > 0, !plan.items.isEmpty { body += " " + L("\(skipped) skipped.") }
        if dryRun {
            body += " " + L("Dev build: nothing was changed on disk.")
        } else if let f = free {
            body += " " + L("\(f.name) has \(Fmt.diskBytes(f.bytes)) free.")
        }
        return AppNotification(id: AutoCleanRun.doneID, kind: .autoCleanDone, title: devTitle(title, env), body: body,
                               actions: [Action(id: .history, title: L("View history"))])
    }

    static func disk(_ event: DiskAlertEvent, safeBytes: Int64?, environment env: AppEnvironment) -> AppNotification {
        let free = Fmt.diskBytes(event.freeBytes)
        if event.level == .critical {
            return AppNotification(
                id: "disk." + event.mount, kind: .diskCritical,
                title: devTitle(L("\(event.volume) has only \(free) left"), env),
                body: L("Below the critical threshold of \(event.thresholdGB) GB. Builds and simulators may fail."),
                actions: [Action(id: .open, title: L("Open Agent Sweeper"), prominent: true)])
        }
        var body = L("Below the \(event.thresholdGB) GB threshold.")
        var actions = [Action(id: .open, title: L("View details"))]
        if let s = safeBytes, s > 0 {
            body += " " + L("\(Fmt.bytes(s)) can be cleaned safely right now.")
            actions.insert(Action(id: .cleanSafe, title: L("Clean \(Fmt.bytes(s))"), prominent: true), at: 0)
        }
        return AppNotification(id: "disk." + event.mount, kind: .diskWarning,
                               title: devTitle(L("\(event.volume) has \(free) left"), env), body: body, actions: actions)
    }

    // MARK: Growth (SPEC §9.2)

    /// One notice for the findings of one run: the largest leads, the others are counted.
    static func growth(_ findings: [GrowthFinding], environment env: AppEnvironment) -> AppNotification? {
        guard let f = findings.first else { return nil }
        var info: [String: String] = ["key": f.muteKey]
        if let id = f.itemID { info["item"] = id }
        if let c = f.category { info["category"] = c.rawValue }
        let more = findings.count - 1
        if f.kind == .driveDrop {
            let span = f.window <= 3600 ? L("in an hour") : L("in 24 hours")
            let causes = f.causes.map { "\(GrowthCopy.name($0)) +\(Fmt.bytes($0.delta))" }.joined(separator: ", ")
            let body = causes.isEmpty ? L("Not in the folders Agent Sweeper watches.") : L("Mostly: \(causes).")
            if let c = f.causes.first { info["item"] = c.itemID; info["category"] = c.category?.rawValue }
            return AppNotification(id: "growth.drop", kind: .growthDrop,
                                   title: devTitle(L("\(f.title) lost \(Fmt.bytes(f.delta)) \(span)"), env),
                                   body: body, actions: [Action(id: .growthView, title: L("View"), prominent: true)], info: info)
        }
        if f.kind == .bigFile, let file = f.bigFile {
            info["path"] = file.path
            let where_ = CategoryCopy.title(f.category ?? .caches)
            var body = "\(f.title) · \((file.path as NSString).lastPathComponent)"
            if more > 0 { body += " · " + L("and \(more) more") }
            return AppNotification(id: "growth.file", kind: .growthFile,
                                   title: devTitle(L("New \(Fmt.bytes(file.bytes)) file in \(where_)"), env), body: body,
                                   actions: [Action(id: .revealFile, title: L("Show in Finder"), prominent: true),
                                             Action(id: .growthIgnore, title: L("Ignore this item"))], info: info)
        }
        let title: String
        switch f.kind {
        case .newLarge: title = L("New \(GrowthCopy.kindName(f)) \(f.title) is \(Fmt.bytes(f.bytes))")
        case .categoryGrowth: title = L("\(GrowthCopy.name(f)) grew \(Fmt.bytes(f.delta)) in 24 hours")
        default: title = L("\(GrowthCopy.name(f)) grew \(Fmt.bytes(f.delta))")
        }
        var body = f.topChild.map { L("Mostly in \($0.name) (\(Fmt.bytes($0.bytes))).") } ?? ""
        if f.kind == .unusual { body = (L("More than usual.") + " " + body).trimmingCharacters(in: .whitespaces) }
        if more > 0 {
            let others = findings.dropFirst().prefix(2).map { "\(GrowthCopy.name($0)) +\(Fmt.bytes($0.delta))" }.joined(separator: ", ")
            body = (body + " " + L("Also: \(others).")).trimmingCharacters(in: .whitespaces)
        }
        var actions = [Action(id: .growthView, title: L("View"), prominent: true)]
        if f.itemID != nil { actions.append(Action(id: .growthIgnore, title: L("Ignore this item"))) }
        return AppNotification(id: "growth.item", kind: .growth, title: devTitle(title, env), body: body,
                               actions: actions, info: info)
    }

    static func growthWeekly(safeBytes: Int64, lastWeek: Int64?, environment env: AppEnvironment) -> AppNotification {
        var body = ""
        if let w = lastWeek, safeBytes - w >= GrowthDetector.gb {
            body = L("\(Fmt.bytes(safeBytes - w)) more than last week.")
        }
        return AppNotification(id: "growth.weekly", kind: .growthWeekly,
                               title: devTitle(L("This week: \(Fmt.bytes(safeBytes)) safe to clean"), env), body: body,
                               actions: [Action(id: .cleanSafe, title: L("Clean \(Fmt.bytes(safeBytes))…"), prominent: true),
                                         Action(id: .preview, title: L("Preview"))])
    }

    /// Both update notices share one id: the "ready" notice replaces the "available" one.
    static let updateID = "update"

    /// One per version (SPEC §9.1): `UpdateChecker` remembers the last version it posted for.
    static func updateAvailable(version v: String, environment env: AppEnvironment) -> AppNotification {
        AppNotification(id: updateID, kind: .updateAvailable,
                        title: devTitle(L("Agent Sweeper \(v) is available"), env),
                        body: L("See what's new and install it when you are ready."),
                        actions: [Action(id: .viewUpdate, title: L("View Update"), prominent: true)])
    }

    static func updateReady(version v: String, environment env: AppEnvironment) -> AppNotification {
        AppNotification(id: updateID, kind: .updateReady,
                        title: devTitle(L("Agent Sweeper \(v) is ready to install"), env),
                        body: L("Downloaded and verified. It installs when you quit, or now and reopens."),
                        actions: [Action(id: .installUpdate, title: L("Install Update"), prominent: true)])
    }

    /// Buttons of each kind, for registering the categories (titles in the current language).
    static func actions(for kind: NotificationKind) -> [Action] {
        switch kind {
        case .autoCleanPending: return [Action(id: .cancelAutoClean, title: L("Cancel this time")), Action(id: .preview, title: L("Preview"))]
        case .diskWarning: return [Action(id: .cleanSafe, title: L("Clean safe items…")), Action(id: .open, title: L("View details"))]
        case .diskCritical: return [Action(id: .open, title: L("Open Agent Sweeper"))]
        case .autoCleanDone: return [Action(id: .history, title: L("View history"))]
        case .updateAvailable: return [Action(id: .viewUpdate, title: L("View Update"))]
        case .updateReady: return [Action(id: .installUpdate, title: L("Install Update"))]
        case .growth: return [Action(id: .growthView, title: L("View")), Action(id: .growthIgnore, title: L("Ignore this item"))]
        case .growthDrop: return [Action(id: .growthView, title: L("View"))]
        case .growthFile: return [Action(id: .revealFile, title: L("Show in Finder")), Action(id: .growthIgnore, title: L("Ignore this item"))]
        case .growthWeekly: return [Action(id: .cleanSafe, title: L("Clean safe items…")), Action(id: .preview, title: L("Preview"))]
        case .batteryRunning, .memoryHeavy: return [Action(id: .reviewRunning, title: L("Review…"))]
        }
    }
}

/// Posts notifications. The app's implementation asks for permission the first time it posts.
protocol Notifying: AnyObject {
    func post(_ n: AppNotification)
    func withdraw(id: String)
    /// Whether a notice posted now can reach the user (permission granted, alerts not turned off).
    /// An automatic run never cleans without its 60-second notice (SPEC §9).
    func canAlert() async -> Bool
}

/// Keeps what was posted (tests, and the dev build's log).
final class RecordingNotifier: Notifying {
    private(set) var posted: [AppNotification] = []
    private(set) var withdrawn: [String] = []
    var alertsAllowed = true
    func post(_ n: AppNotification) { posted.append(n) }
    func withdraw(id: String) { withdrawn.append(id) }
    func canAlert() async -> Bool { alertsAllowed }
}
