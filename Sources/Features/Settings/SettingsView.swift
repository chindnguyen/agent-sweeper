import SwiftUI
import AppKit

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, automatic, files, running
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return L("General")
        case .automatic: return L("Automatic")
        case .files: return L("Your files")
        case .running: return L("Running", context: "settings tab")
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .automatic: return "clock.arrow.circlepath"
        case .files: return "doc.on.doc"
        case .running: return "memorychip"
        }
    }

    /// Tabs in the sidebar: Running only once running processes ship (SPEC §15).
    static var shown: [SettingsTab] { allCases.filter { $0 != .running || RunningProcesses.isBuilt } }
}

/// Settings as a popup over the main window (DESIGN §4): a title bar with Close, the tabs in a
/// column on the left, the selected tab on the right. Fixed width; the height is set once when it
/// opens (the first tab's content, at least 520, up to the window) and kept when switching tabs, so
/// the panel does not jump; a longer tab scrolls. Every change saves at once; there is no Save button.
struct SettingsPopup: View {
    @ObservedObject var model: SettingsModel
    var onClose: () -> Void
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    /// Measured once per opening; nil until the first tab has been laid out.
    @State private var contentHeight: CGFloat?
    static let minContentHeight: CGFloat = 520

    static let sidebarWidth: CGFloat = 200
    static let contentWidth: CGFloat = 660
    static let headerHeight: CGFloat = 52
    static var width: CGFloat { sidebarWidth + 1 + contentWidth }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Dims the window; a click outside closes, like Esc and the close button.
                Color.black.opacity(0.55)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onClose)
                    .accessibilityHidden(true)
                panel(maxHeight: max(240, geo.size.height - 64))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            model.reloadIfUnchanged()
            model.countRepos()
        }
        // The gated confirmations (screen 15, gated alerts) still open as a sheet.
        .sheet(isPresented: Binding(get: { model.pending != nil && !isSnapshot },
                                    set: { if !$0 { model.cancelPending() } })) {
            PendingGateView(model: model)
                .environment(\.palette, p)
        }
    }

    private func panel(maxHeight: CGFloat) -> some View {
        let body = min(contentHeight ?? Self.minContentHeight, maxHeight - Self.headerHeight)
        return VStack(spacing: 0) {
            HStack {
                Text(L("Settings")).font(Typo.sans(15, .semibold)).foregroundColor(p.text)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .foregroundColor(p.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .keyboardShortcut(.cancelAction)
                .help(L("Close"))
                .accessibilityLabel(L("Close"))
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .frame(height: Self.headerHeight)
            .overlay(Rule(color: p.border), alignment: .bottom)
            HStack(alignment: .top, spacing: 0) {
                sidebar
                    .frame(width: Self.sidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(p.sidebar)
                Rectangle().fill(p.border).frame(width: 1)
                content(height: body)
            }
            .frame(height: body)
        }
        .frame(width: Self.width)
        .background(p.bg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(p.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        .foregroundColor(p.text)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.shown) { t in
                let on = t == model.tab
                Button { model.tab = t } label: {
                    HStack(spacing: 10) {
                        Image(systemName: t.icon).font(.system(size: 13)).frame(width: 18)
                            .foregroundColor(on ? p.text : p.secondary)
                        Text(t.title).font(Typo.body).foregroundColor(on ? p.text : p.body)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 6).fill(on ? p.control : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(12)
    }

    @ViewBuilder private func content(height: CGFloat) -> some View {
        let page = SettingsTabPage(model: model, tab: model.tab)
            .frame(width: Self.contentWidth, alignment: .topLeading)
            .background(GeometryReader { g in
                Color.clear.preference(key: SettingsContentHeight.self, value: g.size.height)
            })
        Group {
            if isSnapshot {
                page   // ImageRenderer draws nothing inside a ScrollView.
            } else {
                ScrollView { page }
            }
        }
        .frame(width: Self.contentWidth, height: height, alignment: .top)
        .onPreferenceChange(SettingsContentHeight.self) { h in
            // Kept for the rest of this opening: switching tabs never moves the panel.
            if contentHeight == nil, h > 0 { contentHeight = max(Self.minContentHeight, h) }
        }
    }
}

private struct SettingsContentHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// One tab's settings, padded as in the design.
struct SettingsTabPage: View {
    @ObservedObject var model: SettingsModel
    let tab: SettingsTab

    var body: some View {
        Group {
            switch tab {
            case .general: GeneralSettingsPage(model: model)
            case .automatic: AutomaticSettingsPage(model: model)
            case .files: FilesSettingsPage(model: model)
            case .running: RunningSettingsPage(model: model)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// Tab bar + the selected page, as one pane. Rendered directly by snapshot tests.
struct SettingsContent: View {
    @ObservedObject var model: SettingsModel
    @Binding var tab: SettingsTab
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(spacing: 0) {
            if isSnapshot { titleBar }
            tabBar
            SettingsTabPage(model: model, tab: tab)
        }
        .background(p.bg)
        .foregroundColor(p.text)
        // Screen 15 / gated alerts: the confirm button unlocks only with the checkbox (SPEC §8).
        .sheet(isPresented: Binding(get: { model.pending != nil && !isSnapshot },
                                    set: { if !$0 { model.cancelPending() } })) {
            PendingGateView(model: model)
                .environment(\.palette, p)
        }
    }

    /// Title bar as drawn in the design (snapshots only; the app uses the window's own).
    private var titleBar: some View {
        ZStack {
            Text(tab.title).font(Typo.bodySemibold).foregroundColor(p.text)
            HStack { SnapshotTrafficLights(); Spacer() }.padding(.horizontal, 14)
        }
        .frame(height: 44)
        .background(p.sidebar)
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.shown) { t in
                let on = t == tab
                Button { tab = t } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 17, weight: .light))
                            .frame(height: 20)
                        Text(t.title).font(Typo.caption)
                    }
                    .foregroundColor(on ? p.accent : p.body)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 3).fill(on ? p.accentBg : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(p.sidebar)
        .overlay(Rule(color: p.border), alignment: .bottom)
    }
}

// MARK: - General (screen 5)

struct GeneralSettingsPage: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(L("Language & appearance")) {
                SettingsGroup {
                    SettingsRow(L("Interface language"),
                                subtitle: L("Match system uses the language of macOS, currently \(model.languageName(model.systemLanguage()))")) {
                        SelectMenu(options: SettingsModel.languageOrder.map { ($0, model.languageTitle($0)) },
                                   selection: Binding(get: { model.language }, set: { model.language = $0 }))
                    }
                    SettingsRow(L("Appearance"),
                                subtitle: L("Match system uses the light or dark mode of macOS, currently \(model.systemIsDark() ? L("Dark") : L("Light"))"),
                                last: true) {
                        SelectMenu(options: AppAppearance.allCases.map { ($0, model.appearanceTitle($0)) },
                                   selection: Binding(get: { model.appearance }, set: { model.appearance = $0 }))
                    }
                }
            }

            SettingsSection(L("Scan scope")) {
                SettingsGroup {
                    folders
                    Rule(color: p.line)
                    SettingsRow(L("Git worktree idle after"), subtitle: L("Worktrees with unmerged or unsaved work are never cleaned")) {
                        days(model.worktreeIdleDays, label: L("Days"), range: 1...365) { model.worktreeIdleDays = $0 }
                    }
                    SettingsRow(L("Merged and clean worktrees after"), subtitle: L("The work is in main: they wait less")) {
                        days(model.worktreeMergedIdleDays, label: L("Days"), range: 1...max(1, model.worktreeIdleDays)) { model.worktreeMergedIdleDays = $0 }
                    }
                    SettingsRow(L("Treat as old when unused for"), subtitle: L("Sessions, simulators, agent folders"), last: true) {
                        days(model.staleDays, label: L("Days")) { model.staleDays = $0 }
                    }
                }
            }

            SettingsSection(L("Categories")) {
                SettingsGroup { categoryGrid }
            }

            SettingsSection(L("Safety", context: "settings")) {
                SettingsGroup {
                    SettingsRow(L("Your data goes to the Trash"), subtitle: L("Always on. Only caches that rebuild themselves are deleted outright.")) {
                        PillToggle(isOn: true, locked: true, label: L("Always on"))
                    }
                    SettingsRow(L("Also delete merged branches when removing worktrees"),
                                subtitle: L("Uses git branch -d only, which refuses unmerged branches · asks for confirmation when turned on")) {
                        PillToggle(isOn: model.deleteMergedBranches, label: L("Delete merged branches")) { model.setDeleteMergedBranches($0) }
                    }
                    SettingsRow(L("Suggest sharing after a clean"),
                                subtitle: L("When a clean reclaims 5 GB or more · nothing is sent automatically")) {
                        PillToggle(isOn: model.sharePrompt, label: L("Suggest sharing after a clean")) { model.sharePrompt = $0 }
                    }
                    SettingsRow(L("Open at login"), subtitle: L("Runs in the background, rescans every \(model.settings.rescanIntervalHours) hours")) {
                        PillToggle(isOn: model.launchAtLogin, label: L("Open at login")) { model.setLaunchAtLogin($0) }
                    }
                    SettingsRow(L("Show icon in the menu bar"), subtitle: L("When off, open the app from the Dock or Launchpad"),
                                last: model.updates == nil) {
                        PillToggle(isOn: model.showMenuBarIcon, label: L("Show icon in the menu bar")) { model.setShowMenuBarIcon($0) }
                    }
                    if let updates = model.updates {
                        UpdatesSettingsRow(checker: updates, autoCheck: model.updatesAutoCheck,
                                           setAutoCheck: model.setUpdatesAutoCheck,
                                           autoInstall: model.updatesAutoInstall,
                                           setAutoInstall: model.setUpdatesAutoInstall)
                    }
                }
            }
        }
    }

    private func days(_ value: Int, label: String, range: ClosedRange<Int> = 1...3650,
                      _ set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            NumberBox(value: value, label: label, range: range, commitsWhileTyping: true, onCommit: set)
            Text(L("days")).font(Typo.small).foregroundColor(p.secondary)
        }
    }

    // MARK: Folders

    private var folders: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Project folders")).font(Typo.body)
                    Text(L("The app looks for repos in each folder and one level down")).font(Typo.small).foregroundColor(p.secondary)
                }
                Spacer()
                Button(L("Add…")) { chooseFolder() }.buttonStyle(.sweep(.secondary))
            }
            if model.folderRows.isEmpty {
                Text(L("No folder yet. Add one, or find suggestions from agent history."))
                    .font(Typo.small).foregroundColor(p.muted)
                    .padding(.vertical, 4)
            }
            ForEach(model.folderRows) { row in folderRow(row) }
            ForEach(model.suggestions, id: \.path) { s in suggestionRow(s) }
            Button(model.isSuggesting ? L("Looking at agent history…") : L("Find suggestions again from agent history")) {
                model.findSuggestions()
            }
            .buttonStyle(.plain)
            .font(Typo.small)
            .foregroundColor(p.accent)
            .disabled(model.isSuggesting)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func folderRow(_ row: FolderRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder").font(.system(size: 12)).foregroundColor(row.accessible ? p.accent : p.muted)
            Text(row.folder.path).font(Typo.mono(12)).foregroundColor(row.accessible ? p.text : p.muted)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(model.folderMeta(row)).font(Typo.mono(11)).foregroundColor(row.accessible ? p.secondary : p.review)
                .lineLimit(1).fixedSize()
            Button(L("Remove", context: "folder")) { model.removeFolder(row.folder.path) }
                .buttonStyle(.sweep(.secondary))
                .controlSize(.small)
                .accessibilityLabel(L("Remove \(row.folder.path) from the list"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.panel))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.border, lineWidth: 1))
    }

    private func suggestionRow(_ s: FolderSuggester.Suggestion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 11)).foregroundColor(p.accent)
            Text(s.path).font(Typo.mono(12)).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(OnboardingCopy.suggestionMeta(s)).font(Typo.mono(11)).foregroundColor(p.secondary).lineLimit(1).fixedSize()
            Button("+ " + L("Add")) { model.addFolder(s.path, source: .auto) }
                .buttonStyle(.sweep(.secondary))
                .disabled(!s.accessible)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.accentBg))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.accentBorder, lineWidth: 1))
    }

    private func chooseFolder() {
        guard !isSnapshot, let path = FolderPicker.choose() else { return }
        model.addFolder(path, source: .manual)
    }

    // MARK: Categories

    private var categoryGrid: some View {
        let cats = CategoryCopy.settingsOrder   // the user's files have their own tab
        return VStack(spacing: 0) {
            ForEach(0..<(cats.count + 1) / 2, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { c in
                        let i = r * 2 + c
                        if i < cats.count {
                            CheckRow(title: CategoryCopy.title(cats[i]), isOn: model.isEnabled(cats[i])) { model.setEnabled(cats[i], $0) }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if c == 0 { Rectangle().fill(p.line).frame(width: 1) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if r < (cats.count + 1) / 2 - 1 { Rule(color: p.line) }
            }
        }
    }
}

// MARK: - Your files (screen 22)

struct FilesSettingsPage: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(L("Installers in Downloads")) {
                SettingsGroup {
                    SettingsRow(L("Find installers you're done with"),
                                subtitle: L(".dmg and .pkg files directly in ~/Downloads · macOS asks for access when turned on"), bold: true) {
                        PillToggle(isOn: model.isEnabled(.installers), label: L("Installers")) { model.setEnabled(.installers, $0) }
                    }
                    SettingsRow(L("Safe when not opened for"), subtitle: L("And the app inside is installed at the same or a newer version")) {
                        days(model.installersStaleDays) { model.installersStaleDays = $0 }
                    }
                    SettingsRow(L("Also list .pkg and .mpkg packages"), subtitle: L("Always to review: the app inside can't be read"), last: true) {
                        PillToggle(isOn: model.installersIncludePkg, label: L("Also list .pkg and .mpkg packages")) { model.installersIncludePkg = $0 }
                    }
                }
            }
            SettingsSection(L("Screenshots")) {
                SettingsGroup {
                    SettingsRow(L("Find old screenshots and screen recordings"),
                                subtitle: L("On the Desktop and where macOS saves screenshots: \(model.screenshotLocation) · macOS asks for access when turned on"), bold: true) {
                        PillToggle(isOn: model.isEnabled(.screenshots), label: L("Screenshots")) { model.setEnabled(.screenshots, $0) }
                    }
                    SettingsRow(L("Only list screenshots older than"), subtitle: L("Never opened again → safe; opened → to review")) {
                        days(model.screenshotsMinAgeDays) { model.screenshotsMinAgeDays = $0 }
                    }
                    SettingsRow(L("Include screen recordings"), subtitle: L(".mov files named \"Screen Recording …\"")) {
                        PillToggle(isOn: model.screenshotsIncludeRecordings, label: L("Include screen recordings")) { model.screenshotsIncludeRecordings = $0 }
                    }
                    // Status only: the switch is in Settings › Automatic, under the main one.
                    SettingsRow(L("Move to Trash automatically"),
                                subtitle: model.screenshotsAutoTrashStatus,
                                subtitleColor: model.screenshotsAutoTrashBlocked ? p.review : nil, last: true) {
                        LinkButton(title: L("Change in Automatic")) { model.tab = .automatic }
                    }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "shield").font(.system(size: 12)).foregroundColor(p.accent).padding(.top, 1)
                (Text(L("Your files only go to the Trash. Installers are ")) + Text(L("never")).bold()
                    + Text(L(" cleaned automatically; screenshots only if you turn that on in Settings › Automatic. Files with a Finder tag, and renamed screenshots, are always kept.")))
                    .font(Typo.small).foregroundColor(p.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }

    private func days(_ value: Int, _ set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            NumberBox(value: value, label: L("Days"), commitsWhileTyping: true, onCommit: set)
            Text(L("days")).font(Typo.small).foregroundColor(p.secondary)
        }
    }
}

// MARK: - Running (SPEC §15.7)

struct RunningSettingsPage: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(L("Running processes")) {
                SettingsGroup {
                    SettingsRow(L("Find what agents left running"),
                                subtitle: L("Agent sessions, MCP servers, dev servers and Docker stacks · reads the command line of your processes and the config files that declare MCP servers, stops nothing on its own"),
                                bold: true) {
                        PillToggle(isOn: model.processesEnabled, label: L("Running processes")) { model.processesEnabled = $0 }
                    }
                    SettingsRow(L("Session idle after"), subtitle: L("No activity for longer → to review. Never stopped automatically.")) {
                        number(model.processesIdleHours, unit: L("hours"), label: L("Session idle after"),
                               range: AppSettings.processesIdleHoursRange) { model.processesIdleHours = $0 }
                    }
                    SettingsRow(L("Task stuck after no progress for"), subtitle: L("A command whose CPU time has not moved · watch mode and dev servers excepted")) {
                        number(model.processesStuckMinutes, unit: L("min"), label: L("Task stuck after no progress for"),
                               range: AppSettings.processesStuckMinutesRange) { model.processesStuckMinutes = $0 }
                    }
                    SettingsRow(L("Tell me when agent processes hold too much RAM"),
                                subtitle: model.memoryAlertsHint
                                    ?? L("A quarter of the Mac's memory or more, at least 4 GB · never stops anything"),
                                subtitleColor: model.memoryAlertsHint == nil ? nil : p.review, last: true) {
                        PillToggle(isOn: model.memoryAlerts, label: L("Memory alerts")) { model.memoryAlerts = $0 }
                    }
                }
            }
            if RunningProcesses.batteryBuilt { SettingsSection(L("Battery")) {
                SettingsGroup {
                    SettingsRow(L("Tell me what is still running on battery"),
                                subtitle: model.batteryAlertsHint
                                    ?? L("One notification per unplug, at most every 2 hours · never stops anything"),
                                subtitleColor: model.batteryAlertsHint == nil ? nil : p.review, bold: true) {
                        PillToggle(isOn: model.batteryAlerts, label: L("Battery alerts")) { model.batteryAlerts = $0 }
                    }
                    SettingsRow(L("Check again while on battery every"), last: true) {
                        number(model.batteryRecheckMinutes, unit: L("min"), label: L("Check again while on battery every"),
                               range: AppSettings.batteryRecheckMinutesRange, enabled: model.batteryAlerts && model.processesEnabled) {
                            model.batteryRecheckMinutes = $0
                        }
                    }
                }
            } }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "shield").font(.system(size: 12)).foregroundColor(p.accent).padding(.top, 1)
                (Text(L("Processes are ")) + Text(L("never")).bold()
                    + Text(L(" stopped automatically. Stopping one deletes nothing on disk, and always asks first.")))
                    .font(Typo.small).foregroundColor(p.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }

    private func number(_ value: Int, unit: String, label: String, range: ClosedRange<Int>, enabled: Bool? = nil,
                        _ set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            NumberBox(value: value, width: 52, label: label, enabled: enabled ?? model.processesEnabled, range: range,
                      commitsWhileTyping: true, onCommit: set)
            Text(unit).font(Typo.small).foregroundColor(p.secondary)
        }
    }
}

// MARK: - Automatic (screen 6)

struct AutomaticSettingsPage: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(L("Automatic cleaning")) {
                if model.autoCleanBlocked { notificationsWarning }
                SettingsGroup {
                    SettingsRow(L("Clean safe items automatically"),
                                subtitle: model.autoCleanLocked
                                    ? model.autoCleanLockReason
                                    : L("Runs in the background when a condition below is met · asks for confirmation when turned on"),
                                bold: true) {
                        PillToggle(isOn: model.autoCleanEnabled, locked: model.autoCleanLocked,
                                   label: L("Clean safe items automatically")) { model.setAutoClean($0) }
                    }
                    SettingsRow(L("Also move old screenshots to the Trash"),
                                subtitle: model.screenshotsAutoTrashHint
                                    ?? L("Safe screenshots only, never deleted outright · asks for confirmation when turned on"),
                                subtitleColor: model.screenshotsAutoTrashBlocked ? p.review : nil,
                                titleDimmed: !model.autoCleanEnabled) {
                        PillToggle(isOn: model.screenshotsAutoTrash, locked: !model.autoCleanEnabled,
                                   label: L("Also move old screenshots to the Trash")) { model.setScreenshotsAutoTrash($0) }
                    }
                    conditionRow(L("When free space drops below"), on: model.freeBelowGB != nil,
                                 value: model.freeBelowGB ?? SettingsModel.defaultFreeBelowGB, unit: "GB",
                                 toggle: { model.setFreeBelow(enabled: $0) }, set: { model.setFreeBelow(enabled: true, gb: $0) })
                    conditionRow(L("When safe cleanup exceeds"), on: model.reclaimAboveGB != nil,
                                 value: model.reclaimAboveGB ?? SettingsModel.defaultReclaimAboveGB, unit: "GB",
                                 toggle: { model.setReclaimAbove(enabled: $0) }, set: { model.setReclaimAbove(enabled: true, gb: $0) })
                    scheduleRow
                    SettingsRow(L("Notify before cleaning"), subtitle: L("A notification with a Cancel button, always on"), last: true) {
                        SelectMenu(options: [(model.graceSeconds, L("\(model.graceSeconds) seconds"))],
                                   selection: .constant(model.graceSeconds))
                    }
                    .settingsDimmed(!model.autoCleanEnabled)
                    Rule(color: p.line)
                    // In the same card: it depends on the switch at the top too.
                    SettingsGroupHeader(L("Categories cleaned automatically"), dimmed: !model.autoCleanEnabled)
                    ForEach(Array(SettingsModel.autoCleanChoices.enumerated()), id: \.element) { i, c in
                        CheckRow(title: CategoryCopy.title(c), subtitle: autoSubtitle(c),
                                 subtitleColor: c == .worktrees ? p.review : nil,
                                 isOn: model.isAutoCleaned(c)) { model.setAutoCleaned(c, $0) }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .settingsDimmed(!model.autoCleanEnabled)
                        if i < SettingsModel.autoCleanChoices.count - 1 { Rule(color: p.line) }
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "shield").font(.system(size: 12)).foregroundColor(p.accent).padding(.top, 1)
                    (Text(L("Automatic cleaning only removes items marked ")) + Text(L("Safe")).bold()
                        + Text(L(" that rebuild themselves, and safe screenshots if you turn that on. Simulators, sessions, agent data and everything to review or kept always wait for you.")))
                        .font(Typo.small).foregroundColor(p.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)
            }

            SettingsSection(L("Growth watching")) {
                SettingsGroup {
                    SettingsRow(L("Tell me when something grows unusually fast"), subtitle: L("Read only, cleans nothing"), bold: true) {
                        PillToggle(isOn: model.growthEnabled, label: L("Growth watching")) { model.growthEnabled = $0 }
                    }
                    SettingsRow(L("An item grows more than")) {
                        HStack(spacing: 8) {
                            NumberBox(value: model.growthItemGB, width: 52, label: L("An item grows more than"),
                                      enabled: model.growthEnabled, commitsWhileTyping: true) { model.growthItemGB = $0 }
                            Text(L("GB / 24 h")).font(Typo.small).foregroundColor(p.secondary)
                        }
                    }
                    SettingsRow(L("A single file larger than")) {
                        HStack(spacing: 8) {
                            NumberBox(value: model.growthBigFileGB, width: 52, label: L("A single file larger than"),
                                      enabled: model.growthEnabled, commitsWhileTyping: true) { model.growthBigFileGB = $0 }
                            Text("GB").font(Typo.small).foregroundColor(p.secondary)
                        }
                    }
                    SettingsRow(L("Weekly summary"), subtitle: L("Sunday 10:00, when at least 20 GB is safe to clean")) {
                        PillToggle(isOn: model.growthWeekly, label: L("Weekly summary")) { model.growthWeekly = $0 }
                    }
                    SettingsRow(L("Ignored items"), subtitle: L("No growth notice for 30 days after \"Ignore this item\""), last: true) {
                        HStack(spacing: 10) {
                            Text(L("\(model.growthMutedCount) items")).font(Typo.small).foregroundColor(p.secondary)
                            Button(L("Clear")) { model.clearGrowthMuted() }
                                .buttonStyle(.sweep(.secondary))
                                .disabled(model.growthMutedCount == 0)
                        }
                    }
                }
            }

            SettingsSection(L("Disk space alerts")) {
                SettingsGroup {
                    SettingsRow(L("Alert when the disk is almost full"), subtitle: L("macOS notification, the menu bar icon changes color"), bold: true) {
                        PillToggle(isOn: model.alertsEnabled, label: L("Disk space alerts")) { model.alertsEnabled = $0 }
                    }
                    thresholdRow(L("Warn below"), color: p.review, value: model.warnBelowGB) { model.warnBelowGB = $0 }
                    thresholdRow(L("Critical below"), color: p.danger, value: model.criticalBelowGB) { model.criticalBelowGB = $0 }
                    SettingsRow(L("Watched disks"), last: true) {
                        HStack(spacing: 14) {
                            ForEach(model.volumeChoices) { v in
                                CheckRow(title: v.name, isOn: model.isWatched(v)) { model.setWatched(v, $0) }.fixedSize()
                            }
                        }
                    }
                }
                if let s = model.alertStatus {
                    let color = s.critical ? p.danger : p.review
                    HStack(spacing: 10) {
                        Circle().fill(color).frame(width: 8, height: 8)
                        Text(s.critical
                             ? L("\(s.volume) has \(Fmt.diskBytes(s.freeBytes)) free right now, below the critical threshold.")
                             : L("\(s.volume) has \(Fmt.diskBytes(s.freeBytes)) free right now, below the warning threshold."))
                            .font(Typo.small).foregroundColor(color)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 3).fill(s.critical ? p.dangerSheetBg : p.warnBannerBg))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(s.critical ? p.dangerSheetBorder : p.accentBorder, lineWidth: 1))
                }
            }
        }
        .onAppear { model.onCheckNotifications() }
        // Back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.onCheckNotifications()
        }
    }

    private var notificationsWarning: some View {
        HStack(spacing: 10) {
            Image(systemName: Icons.warning).font(.system(size: 12)).foregroundColor(p.review)
            Text(L("Automatic cleaning cannot run: notifications are off for Agent Sweeper. It only cleans after a notice you can cancel."))
                .font(Typo.small).foregroundColor(p.review)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(L("Open System Settings")) { SettingsModel.openNotificationSettings() }
                .buttonStyle(.sweep(.secondary))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 3).fill(p.warnBannerBg))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.accentBorder, lineWidth: 1))
    }

    private func autoSubtitle(_ c: Category) -> String? {
        switch c {
        case .caches: return L("Skipped while the app that owns the cache is open")
        case .worktrees: return L("Also deletes git-ignored files such as .env and node_modules · asks for confirmation when turned on")
        case .simulators: return L("Only simulators whose runtime was removed")
        default: return nil
        }
    }

    private func conditionRow(_ title: String, on: Bool, value: Int, unit: String,
                              toggle: @escaping (Bool) -> Void, set: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                CheckRow(title: title, isOn: on, action: toggle)
                HStack(spacing: 8) {
                    NumberBox(value: value, width: 52, label: title, enabled: on, commitsWhileTyping: true, onCommit: set)
                    Text(unit).font(Typo.small).foregroundColor(p.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .settingsDimmed(!model.autoCleanEnabled)   // not the rule below: all separators look the same
            Rule(color: p.line)
        }
    }

    private var scheduleRow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                CheckRow(title: L("On a schedule"), isOn: model.schedule != nil) { model.setSchedule($0 ? .weeklySunday : nil) }
                SelectMenu(options: CleanSchedule.allCases.map { ($0, $0.title) },
                           selection: Binding(get: { model.schedule ?? .weeklySunday }, set: { model.setSchedule($0) }))
                    .opacity(model.schedule == nil && model.autoCleanEnabled ? 0.6 : 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .settingsDimmed(!model.autoCleanEnabled)
            Rule(color: p.line)
        }
    }

    private func thresholdRow(_ title: String, color: Color, value: Int, _ set: @escaping (Int) -> Void) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(title).font(Typo.body)
                }
                Spacer()
                NumberBox(value: value, width: 52, label: title, commitsWhileTyping: true, onCommit: set)
                Text("GB").font(Typo.small).foregroundColor(p.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Rule(color: p.line)
        }
    }
}

// MARK: - Folder picker

enum FolderPicker {
    /// NSOpenPanel for one folder; nil when cancelled.
    @MainActor static func choose(directory: String? = nil) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: directory ?? NSHomeDirectory())
        panel.message = L("Choose a folder that contains your git projects")
        panel.prompt = L("Choose")
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
