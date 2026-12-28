import SwiftUI

// MARK: - Screen 4: the menu bar panel
//
// A `MenuBarExtra` in window style. Everything it shows comes in a `MenuBarSnapshot` (value) and
// everything it does goes through `MenuBarActions` (closures), so snapshot tests render it from
// sample data without the app running.

/// What the menu shows.
struct MenuBarSnapshot {
    struct Row: Identifiable {
        var id: Category { category }
        var category: Category
        var value: String
        var busy: Bool
    }

    var level: DiskLevel
    /// Watched volume with the least free space.
    var volume: VolumeReading?
    var warnGB: Int
    var criticalGB: Int
    var safeBytes: Int64
    var safeCount: Int
    var rows: [Row]
    var lastScan: Date?
    var isScanning: Bool
    var autoClean: AutoCleanPhase
    var autoCleanEnabled: Bool
    var autoCleanLocked: Bool
    /// "When free space drops below" is on and the disk is under it: a run is coming.
    var autoCleanWillRun: Bool
    /// On, but macOS blocks the notice it needs: it never runs.
    var autoCleanBlocked = false
    var launchAtLogin: Bool
    var loginItemLocked: Bool
    var isDev: Bool
    /// A newer release from the update check (SPEC §9.1): "Agent Sweeper 1.0.1 is available".
    var updateVersion: String? = nil
    /// That version is downloaded and verified: the row installs it ("Install Update (1.0.1)").
    var updateReady = false
    /// Unseen growth findings, as one line under the hero (SPEC §9.2).
    var growthLine: String? = nil
    /// A manual clean just reclaimed this much (≥ 5 GB, SPEC §9.3): the "Reclaimed X · share" row,
    /// until the next scan.
    var shareBytes: Int64? = nil
    /// "Left running · 2.1 GB RAM · 23 processes" (SPEC §15.4), when something can be stopped.
    var runningLine: String? = nil
    /// Under that line, the three rows that weigh most, each with its impact meter and RAM.
    var runningRows: [RunningOverview.Row] = []

    /// The label next to the icon: safe size in whole GB ("30 GB"), or nothing before the first scan.
    var label: String? {
        guard lastScan != nil || safeBytes > 0 else { return nil }
        return Fmt.diskBytes(safeBytes)
    }

    static func rows(from stats: OverviewStats, categories: [Category], pending: (Category) -> Bool) -> [Row] {
        categories.compactMap { c in
            guard let card = stats.card(c) else { return nil }
            let value: String
            if card.itemCount == 0 {
                value = "—"
            } else if card.safeCount == 0, card.reviewCount > 0 {
                value = L("\(card.reviewCount) to review")
            } else if card.hasBytes {
                value = Fmt.bytes(card.totalBytes)
            } else if card.safeCount > 0 {
                value = L("\(card.safeCount) safe")
            } else {
                value = L("\(card.keepCount) kept")
            }
            return Row(category: c, value: value, busy: pending(c))
        }
    }
}

struct MenuBarActions {
    var openCategory: (Category) -> Void = { _ in }
    var cleanSafe: () -> Void = {}
    var openWindow: () -> Void = {}
    var rescan: () -> Void = {}
    var setLaunchAtLogin: (Bool) -> Void = { _ in }
    var setAutoClean: (Bool) -> Void = { _ in }
    var cancelAutoClean: () -> Void = {}
    var openNotificationSettings: () -> Void = {}
    var openSettings: () -> Void = {}
    var openUpdate: () -> Void = {}
    var openGrowth: () -> Void = {}
    var openShare: () -> Void = {}
    var openRunning: () -> Void = {}
    var openRunningPage: (RunningPage) -> Void = { _ in }
    var quit: () -> Void = {}
}

/// Color of the menu bar label for a level (normal = the system's own menu bar color).
extension DiskLevel {
    func tint(_ p: Palette) -> Color? {
        switch self {
        case .normal: return nil
        case .warning: return p.review
        case .critical: return p.danger
        }
    }
}

struct MenuBarPanel: View {
    let state: MenuBarSnapshot
    let actions: MenuBarActions
    var now: Date = Date()
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            banner
            hero
            divider
            ForEach(state.rows) { row in
                MenuRow(title: CategoryCopy.title(row.category), detail: row.value, busy: row.busy) {
                    actions.openCategory(row.category)
                }
            }
            divider
            MenuRow(title: state.safeCount > 0 ? L("Clean \(state.safeCount) safe items…") : L("Nothing safe to clean"),
                    emphasized: state.safeCount > 0, enabled: state.safeCount > 0 && !state.isScanning,
                    action: actions.cleanSafe)
            MenuRow(title: L("Open Agent Sweeper"), detail: "⌘O", action: actions.openWindow)
                .keyboardShortcut("o")
            MenuRow(title: state.isScanning ? L("Scanning…") : L("Rescan"),
                    detail: state.lastScan.map { L("Last \(Fmt.time($0))") }, busy: state.isScanning,
                    enabled: !state.isScanning, action: actions.rescan)
            divider
            MenuCheckRow(title: L("Open at login"), isOn: state.launchAtLogin, locked: state.loginItemLocked,
                         note: state.loginItemLocked ? L("dev build") : nil, action: actions.setLaunchAtLogin)
            MenuCheckRow(title: L("Clean safe items automatically"), isOn: state.autoCleanEnabled,
                         locked: state.autoCleanLocked, note: state.autoCleanLocked ? L("off in dev build") : nil,
                         action: actions.setAutoClean)
            if let v = state.updateVersion {
                MenuRow(title: state.updateReady ? L("Install Update (\(v))") : L("Update to \(v)…"),
                        emphasized: true, action: actions.openUpdate)
            }
            MenuRow(title: L("Settings…"), detail: "⌘,", action: actions.openSettings)
                .keyboardShortcut(",")
            MenuRow(title: L("Quit"), detail: "⌘Q", action: actions.quit)
                .keyboardShortcut("q")
            HStack { Spacer(); VersionLabel() }
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 2)
        }
        .padding(6)
        .frame(width: 320)
        .background(p.surface)
        .foregroundColor(p.text)
    }

    private var divider: some View {
        Rectangle().fill(p.border).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 3)
    }

    // MARK: Banner

    @ViewBuilder private var banner: some View {
        if case .countdown(let deadline, let plan) = state.autoClean {
            let secs = max(0, Int(deadline.timeIntervalSince(now).rounded()))
            bannerBox(color: p.review, fill: p.reviewBg, icon: "clock") {
                VStack(alignment: .leading, spacing: 6) {
                    (Text(L("Cleaning \(Fmt.bytes(plan.bytes)) automatically")).bold()
                        + Text(" · " + L("in \(secs) seconds")))
                    Button(L("Cancel this time"), action: actions.cancelAutoClean)
                        .buttonStyle(.sweep(.secondary))
                        .controlSize(.small)
                }
            }
        } else if case .running = state.autoClean {
            bannerBox(color: p.review, fill: p.reviewBg, icon: "clock") {
                Text(L("Cleaning automatically…")).bold()
            }
        } else if state.level != .normal, let v = state.volume {
            let critical = state.level == .critical
            let threshold = critical ? state.criticalGB : state.warnGB
            bannerBox(color: critical ? p.danger : p.review, fill: critical ? p.dangerSheetBg : p.reviewBg, icon: Icons.warning) {
                VStack(alignment: .leading, spacing: 6) {
                    (Text(critical ? L("\(v.name) is critically low") : L("\(v.name) is almost full")).bold()
                        + Text(" · " + L("\(Fmt.diskBytes(v.freeBytes)) left, below the \(threshold) GB threshold."))
                        + Text(state.autoCleanWillRun ? " " + L("Automatic cleaning will run within minutes.") : ""))
                    if state.autoCleanBlocked { blockedNotice }
                }
            }
        } else if state.autoCleanBlocked {
            bannerBox(color: p.review, fill: p.reviewBg, icon: Icons.warning) {
                VStack(alignment: .leading, spacing: 6) { blockedNotice }
            }
        }
    }

    @ViewBuilder private var blockedNotice: some View {
        Text(L("Automatic cleaning cannot run: notifications are off."))
        Button(L("Open System Settings"), action: actions.openNotificationSettings)
            .buttonStyle(.sweep(.secondary))
            .controlSize(.small)
    }

    private func bannerBox<C: View>(color: Color, fill: Color, icon: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundColor(color).padding(.top, 1)
            content().font(Typo.small).foregroundColor(color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 3).fill(fill))
        .padding(.horizontal, 2)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Safe to clean right now")).font(Typo.small).foregroundColor(p.secondary)
            Text(state.lastScan == nil && state.safeBytes == 0 ? "—" : Fmt.bytes(state.safeBytes))
                .font(Typo.sans(26, .bold)).monospacedDigit().foregroundColor(p.text)
            if let v = state.volume {
                diskBar(v).padding(.top, 4)
                // Free space read at a glance: the number large, colored by the disk level.
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    (Text(Fmt.diskBytes(v.freeBytes)).font(Typo.sans(17, .semibold)).foregroundColor(freeColor)
                        + Text(" " + L("free on \(v.name)")).font(Typo.sans(11)).foregroundColor(p.secondary))
                    Spacer(minLength: 8)
                    (Text(L("after cleaning") + " ").font(Typo.sans(11)).foregroundColor(p.secondary)
                        + Text(Fmt.diskBytes(v.freeBytes + state.safeBytes)).font(Typo.sans(13, .semibold)).foregroundColor(p.safe))
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                .padding(.top, 2)
                .accessibilityElement(children: .combine)
            }
            if let line = state.growthLine {
                GrowthMenuLine(text: line, action: actions.openGrowth).padding(.top, 6)
            }
            if let bytes = state.shareBytes {
                ShareMenuLine(bytes: bytes, action: actions.openShare).padding(.top, 6)
            }
            if let line = state.runningLine {
                RunningMenuLine(text: line, action: actions.openRunning).padding(.top, 6)
                ForEach(state.runningRows) { row in
                    RunningMenuRow(row: row) { actions.openRunningPage(row.page) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var freeColor: Color {
        switch state.level {
        case .critical: return p.danger
        case .normal: return p.text
        default: return p.review
        }
    }

    private func diskBar(_ v: VolumeReading) -> some View {
        GeometryReader { geo in
            let total = Double(max(v.totalBytes ?? (v.freeBytes + state.safeBytes), 1))
            let used = Double(max(0, (v.totalBytes ?? 0) - v.freeBytes)) / total
            let reclaim = min(Double(state.safeBytes) / total, used)
            HStack(spacing: 0) {
                Rectangle().fill(p.faint).frame(width: geo.size.width * (used - reclaim))
                Rectangle().fill(p.safe).frame(width: geo.size.width * reclaim)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 6)
        .background(p.border)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityHidden(true)
    }
}

/// One menu line: title, optional detail on the right, hover highlight.
struct MenuRow: View {
    let title: String
    var detail: String? = nil
    var emphasized = false
    var busy = false
    var enabled = true
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(emphasized ? Typo.bodySemibold : Typo.body)
                    .foregroundColor(!enabled ? p.muted : (emphasized ? p.accent : p.text))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if busy {
                    Spinner(size: 10)
                } else if let detail {
                    Text(detail).font(Typo.small).monospacedDigit().foregroundColor(p.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 4).fill(hover && enabled ? p.accentBg : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
        .pointer(enabled)
    }
}

/// One process row under the "Left running" line: impact meter, what runs, its RAM.
struct RunningMenuRow: View {
    let row: RunningOverview.Row
    let action: () -> Void
    @Environment(\.palette) private var p
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let impact = row.impact {
                    ImpactMeter(impact: impact, compact: true).frame(width: 18, alignment: .leading)
                } else {
                    Color.clear.frame(width: 18, height: 1)
                }
                Text(row.title).font(Typo.body).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if let bytes = row.bytes {
                    Text(Fmt.bytes(bytes)).font(Typo.small).monospacedDigit().foregroundColor(p.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 4).fill(hover ? p.accentBg : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .pointer()
    }
}

/// "Open at login" / "Clean safe items automatically": checkbox line; locked rows say why.
struct MenuCheckRow: View {
    let title: String
    let isOn: Bool
    var locked = false
    var note: String? = nil
    let action: (Bool) -> Void
    @Environment(\.palette) private var p
    @State private var hover = false

    var body: some View {
        Button { if !locked { action(!isOn) } } label: {
            HStack(spacing: 10) {
                CheckBox(state: isOn ? .on : .off, tint: .accent, label: title) {}
                    .allowsHitTesting(false)
                    .opacity(locked ? 0.5 : 1)
                Text(title).font(Typo.body).foregroundColor(locked ? p.muted : p.text).lineLimit(1)
                Spacer(minLength: 8)
                if let note {
                    Image(systemName: Icons.lock).font(.system(size: 10)).foregroundColor(p.muted)
                    Text(note).font(Typo.small).foregroundColor(p.muted).lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 4).fill(hover && !locked ? p.accentBg : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .onHover { hover = $0 }
        .pointer(!locked)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? L("on") : L("off"))
    }
}

/// The icon and label in the menu bar itself: branch glyph + safe size, tinted by disk level.
struct MenuBarLabelContent: View {
    let label: String?
    let level: DiskLevel
    let isDev: Bool
    var palette: Palette = .dark

    var body: some View {
        let tint = level.tint(palette)
        HStack(spacing: 4) {
            // The brand glyph (DESIGN §6); tinted review/danger when the disk is low.
            Image("MenuBarIcon")
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)
            if isDev { Text("DEV").font(.system(size: 9, weight: .heavy)) }
            if let label { Text(label).font(.system(size: 13, weight: .semibold)).monospacedDigit() }
        }
        .foregroundColor(tint ?? palette.text)
    }
}
