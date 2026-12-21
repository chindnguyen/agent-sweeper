import SwiftUI
import AppKit

/// The main window (DESIGN §6: 1232×752, min 960×560): sidebar + page, confirmation sheets.
struct MainWindow: View {
    /// Shared with the menu bar (one scan for both).
    @ObservedObject var store: SweeperStore
    /// Shown in the Settings popup.
    var settings: SettingsModel? = nil
    @AppStorage(SettingsKey.language) private var language = AppLanguage.system.rawValue

    var body: some View {
        ThemedRoot {
            MainContent(store: store, settings: settings)
                .id(language)   // strings are looked up at render time; rebuild on language change
                .devBanner()
                .frame(minWidth: 960, minHeight: 560)
                .onAppear {
                    Typo.registerBundledFonts()
                    if store.lastScan == nil { store.rescan() }
                    store.startLive()
                }
                .onDisappear { store.stopLive() }
                .onChange(of: language) { _ in store.rescan() }
        }
    }
}

/// Sidebar + routed page + sheet. Also rendered directly by snapshot tests.
struct MainContent: View {
    @ObservedObject var store: SweeperStore
    var settings: SettingsModel? = nil
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    /// 0 = never dragged: the width that shows every name and size in full (`SidebarWidth.fitting`).
    @AppStorage(SidebarWidth.key) private var sidebarWidth: Double = 0

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(store: store, settings: settings, width: isSnapshot ? SidebarWidth.standard : SidebarWidth.resolved(sidebarWidth))
            SidebarDivider(width: $sidebarWidth)
            Group {
                switch store.route {
                case .overview: OverviewView(store: store)
                case .category(let c): CategoryPageView(store: store, category: c)
                case .running(let page): RunningPageView(store: store, page: page)
                }
            }
            // The gear on every page header opens the Settings popup.
            .environment(\.openSettingsAction, { store.openSettings() })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.bg)
        }
        .background(p.bg)
        .foregroundColor(p.text)
        .overlay {
            if store.showingSettings, let settings {
                SettingsPopup(model: settings) { store.closeSettings() }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.showingSettings)
        .sheet(isPresented: Binding(get: { store.confirm != nil && !isSnapshot },
                                    set: { if !$0 { store.cancelConfirm() } })) {
            ConfirmSheetHost(store: store)
                .environment(\.palette, p)
        }
        .sheet(isPresented: Binding(get: { store.shutdown != nil && !isSnapshot },
                                    set: { if !$0 { store.cancelShutdown() } })) {
            if let model = store.shutdown {
                ShutdownSheet(model: model, repos: store.scan(.simulators).repos,
                              onCancel: { store.cancelShutdown() },
                              onConfirm: { acked in
                                  store.shutdown?.acknowledged = acked
                                  store.runShutdown()
                              })
                    .environment(\.palette, p)
            }
        }
        .sheet(isPresented: Binding(get: { store.erase != nil && !isSnapshot },
                                    set: { if !$0 { store.cancelErase() } })) {
            if let model = store.erase {
                EraseSheet(model: model, repos: store.scan(.simulators).repos,
                           onCancel: { store.cancelErase() },
                           onConfirm: { acked in
                               store.erase?.acknowledged = acked
                               store.runErase()
                           })
                    .environment(\.palette, p)
            }
        }
        .sheet(isPresented: Binding(get: { store.stop != nil && !isSnapshot },
                                    set: { if !$0 { store.cancelStop() } })) {
            if let model = store.stop {
                StopSheet(model: model, all: store.running?.items ?? [],
                          onCancel: { store.cancelStop() },
                          onConfirm: { acked in
                              store.stop?.acknowledged = acked
                              store.runStop()
                          })
                    .environment(\.palette, p)
            }
        }
        .sheet(isPresented: Binding(get: { store.showingHistory && !isSnapshot },
                                    set: { if !$0 { store.closeHistory() } })) {
            HistorySheet(history: store.history, home: store.provider.displayHome,
                         focus: store.historyFocus, onClose: { store.closeHistory() })
                .environment(\.palette, p)
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var store: SweeperStore
    /// The Settings popup's model: the appearance switch writes through it, so the popup shows the
    /// same choice. Nil when there is none: the switch then writes the defaults directly.
    var settings: SettingsModel? = nil
    var width: CGFloat = SidebarWidth.standard
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        let stats = store.overview
        VStack(alignment: .leading, spacing: 2) {
            // The lockup goes back to the overview, like a site logo.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { store.route = .overview } label: {
                    // Mark's left edge on the row icons' column (sidebar 10 + row 10); same 10pt gap as a row.
                    BrandLockup(fontSize: 14, iconSize: 28, spacing: 10).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .help(L("Overview"))
                .accessibilityLabel(L("Agent Sweeper, go to Overview"))
                Spacer(minLength: 4)
                VersionLabel()   // right edge on the size column of the rows below
            }
            .padding(.horizontal, 10)
            // Centred on the page header beside it (title + subtitle), not pushed below it.
            .padding(.top, 13)
            .padding(.bottom, store.provider.isSample ? 4 : 12)

            if store.provider.isSample {
                Text(L("Sample data"))
                    .monoLabel(0.8)
                    .foregroundColor(p.review)
                    .padding(.leading, 10 + 28 + 10)  // under the wordmark, past the mark
                    .padding(.bottom, 10)
            }

            item(route: .overview, icon: Icons.overview, title: L("Overview"),
                 value: Fmt.bytes(stats.safeBytes))

            // DESIGN §4: the sidebar is grouped by what cleaning gives back. Free up disk: the six
            // agent categories, then the user's own files (off until turned on, DESIGN §8). It
            // scrolls when the window is too short; Settings and the disk stay at the bottom.
            Group {
                if isSnapshot {
                    // ImageRenderer draws nothing inside a ScrollView: lay the list out and clip it.
                    categoryList(stats).frame(maxHeight: .infinity, alignment: .top).clipped()
                } else {
                    ScrollView(.vertical) { categoryList(stats) }
                }
            }

            Rule(color: p.line).padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
            HStack(spacing: 4) {
                settingsItem
                AppearanceSwitch(settings: settings)
            }
            .padding(.bottom, 8)
            disk
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 14)
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(p.sidebar)
    }

    private func categoryList(_ stats: OverviewStats) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            groupHeader(L("Free up disk"), metric: Fmt.bytes(stats.agentDiskBytes),
                        subtitle: L("Files agents left on your SSD"))
                .help(L("What the agent categories could free: safe and to-review items. Kept items and your own files are not counted."))

            ForEach(SweeperStore.agentOrder) { c in
                let card = stats.card(c)
                item(route: .category(c), icon: Icons.category(c), title: CategoryCopy.title(c),
                     value: card?.headline ?? "—", busy: store.isPending(c) || store.isMeasuring(c))
            }

            subgroupLabel(L("Your own files"), note: L("not from agents"))
            ForEach(Category.fileCategories) { c in
                let on = store.isEnabled(c)
                item(route: .category(c), icon: Icons.category(c), title: CategoryCopy.title(c),
                     value: on ? (stats.card(c)?.headline ?? "—") : L("OFF"), busy: on && (store.isPending(c) || store.isMeasuring(c)), off: !on)
            }

            // SPEC §15.4: what agents left running. Hidden while `processes.enabled` is off.
            if store.runningEnabled {
                let running = store.running
                groupHeader(L("Free up RAM & energy"), metric: running.map { Fmt.bytes($0.reclaimableBytes) } ?? "—",
                            subtitle: L("Processes left running · CPU · battery"))
                    .help(L("Memory held by what agents left running: safe and to-review rows. Kept rows are not counted."))
                ForEach(RunningPage.allCases) { page in
                    item(route: .running(page), icon: page.icon, title: page.title, value: runningValue(page, running),
                         busy: running == nil && store.isReadingRunning)
                }
            }
        }
    }

    /// The number of sessions, MCP servers and dev servers listed, the number of stacks for Docker
    /// ("—" until read). The group header above holds the RAM that can be freed.
    private func runningValue(_ page: RunningPage, _ running: RunningState?) -> String {
        guard let running else { return "—" }
        let items = running.items(on: page)
        switch page {
        case .sessions: return "\(items.filter { $0.process?.group == .session }.count)"
        case .mcp, .dev: return "\(items.count)"
        case .docker:
            guard case .running? = running.docker else { return "—" }
            return RunningCopy.stacks(items.count)
        }
    }

    /// A benefit group: mono uppercase title with its figure on the right (accent), and a short line
    /// saying what it holds.
    private func groupHeader(_ title: String, metric: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(Typo.mono(10.5, .semibold))
                    .tracking(0.85)
                    .textCase(.uppercase)
                    .foregroundColor(p.body)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(metric).font(Typo.mono(11)).monospacedDigit().foregroundColor(p.accent).lineLimit(1).fixedSize()
            }
            Text(subtitle).font(Typo.sans(11)).foregroundColor(p.muted).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// A smaller label inside a group: "Your own files · not from agents".
    private func subgroupLabel(_ title: String, note: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(Typo.sans(11, .semibold)).foregroundColor(p.secondary).lineLimit(1)
            Text("· " + note).font(Typo.sans(11)).foregroundColor(p.muted).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func item(route: Route, icon: String, title: String, value: String, busy: Bool = false, off: Bool = false) -> some View {
        let on = store.route == route
        return Button { store.route = route } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(off ? p.muted : p.accent)
                    .frame(width: 16)
                Text(title).font(Typo.body).foregroundColor(off ? p.secondary : p.text).lineLimit(1)
                    .truncationMode(.tail)   // same size for every name; long ones end in "…"
                Spacer(minLength: 4)
                if busy {
                    // Spinner in place of the number while this category is being scanned.
                    Spinner(size: 11)
                } else if off {
                    Text(value).font(Typo.mono(10.5, .medium)).tracking(0.6).foregroundColor(p.muted)
                        .lineLimit(1).fixedSize()
                } else {
                    Text(value).font(Typo.small).monospacedDigit().foregroundColor(p.secondary).lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 3).fill(on ? p.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// Opens the Settings popup (not a page: the current page stays behind it).
    private var settingsItem: some View {
        Button { store.openSettings() } label: {
            HStack(spacing: 10) {
                Image(systemName: Icons.settings).font(.system(size: 13)).foregroundColor(p.accent).frame(width: 16)
                Text(L("Settings")).font(Typo.body).foregroundColor(p.text).lineLimit(1)
                    .layoutPriority(1)   // keeps the whole word at the narrowest sidebar width
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
    }

    @ViewBuilder private var disk: some View {
        if let d = store.disk {
            let warn = Int64(AppSettings().alertsWarnBelowGB) * 1_000_000_000
            let low = d.freeBytes < warn
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(d.name).font(Typo.sans(12, .semibold)).foregroundColor(p.text)
                    Spacer()
                    HStack(spacing: 6) {
                        if store.isLive { LiveDot(size: 6) }
                        Text(L("\(Fmt.bytes(d.freeBytes)) free")).font(Typo.small).foregroundColor(p.secondary)
                    }
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3).fill(p.border)
                        Rectangle().fill(low ? p.danger : p.accent)
                            .frame(width: geo.size.width * CGFloat(d.totalBytes > 0 ? Double(d.usedBytes) / Double(d.totalBytes) : 0))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .frame(height: 6)
                let others = d.others.map { L("\($0.name) \(Fmt.diskBytes($0.freeBytes)) free") }
                Text(([diskUsage(d)] + others).joined(separator: " · "))
                    .font(Typo.mono(11)).foregroundColor(p.secondary).lineLimit(1)
                if d.purgeableBytes >= 100_000_000 {
                    Text(L("+\(Fmt.bytes(d.purgeableBytes)) macOS can free"))
                        .font(Typo.mono(11)).foregroundColor(p.secondary).lineLimit(1)
                        .help(L("Space macOS frees on its own when needed (system caches, local snapshots). Not counted as free, as in Disk Utility."))
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 4)
        }
    }

    private func diskUsage(_ d: DiskStatus) -> String {
        let used = Int((Double(d.usedBytes) / 1e9).rounded())
        let total = Int((Double(d.totalBytes) / 1e9).rounded())
        return "\(used)/\(total) GB"
    }
}

// MARK: - Resizable sidebar

enum SidebarWidth {
    /// UI-only preference (not an app setting), so it lives here rather than in SettingsKey.
    static let key = "ui.sidebarWidth"
    static let standard: CGFloat = 240
    static let range: ClosedRange<CGFloat> = 200...380

    static func clamp(_ w: CGFloat) -> CGFloat { min(range.upperBound, max(range.lowerBound, w)) }

    /// The stored width, or (0: never dragged, or reset) the width that fits every row.
    static func resolved(_ stored: Double) -> CGFloat { stored > 0 ? clamp(CGFloat(stored)) : fitting }

    /// Wide enough that no sidebar name is cut ("Unused agent data", "Dữ liệu agent không dùng") next
    /// to a wide size ("888.8 GB"), in the current language and font; never below `standard`.
    static let fitting: CGFloat = {
        // Split into typed steps: older Swift compilers (Xcode 16) time out type-checking it as one expression.
        let categories: [Category] = SweeperStore.agentOrder + Category.fileCategories
        let running: [String] = RunningPage.allCases.map(\.title)
        let titles: [String] = categories.map(CategoryCopy.title) + running
        let names: [String] = [L("Overview"), L("Settings")] + titles
        let body: NSFont = Typo.nsSans(13)
        let small: NSFont = Typo.nsSans(12)
        let widths: [CGFloat] = names.map { ($0 as NSString).size(withAttributes: [.font: body]).width }
        let name: CGFloat = widths.max() ?? 0
        let value: CGFloat = ("888.8 GB" as NSString).size(withAttributes: [.font: small]).width
        // sidebar padding 10+10, row padding 10+10, icon 16, three 10pt gaps, spacer 4, a little air
        let chrome: CGFloat = 20 + 20 + 16 + 30 + 4 + 6
        let need: CGFloat = ceil(chrome + name + value)
        // Group header: "FREE UP DISK" (mono, tracked) next to a wide figure, inside the same padding.
        let mono: NSFont = Typo.nsMono(10.5, .semibold)
        let headers: [String] = [L("Free up disk"), L("Free up RAM & energy")]
        let group: CGFloat = headers.map { ($0.uppercased() as NSString).size(withAttributes: [.font: mono, .kern: 0.85]).width }.max() ?? 0
        let groupNeed: CGFloat = ceil(20 + 20 + group + 8 + value + 6)
        return clamp(max(standard, need, groupNeed))
    }()
}

/// The 1pt line between sidebar and page, with an 8pt grab area: drag to resize the sidebar
/// (200–380pt, remembered), double-click to reset to 0 (the fitting width).
struct SidebarDivider: View {
    @Environment(\.palette) private var p
    @Binding var width: Double
    @State private var dragStart: CGFloat?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(hovering || dragStart != nil ? p.accentBorder : p.border)
            .frame(width: 1)
            .overlay(
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active: hovering = true; NSCursor.resizeLeftRight.set()
                        case .ended: hovering = false; if dragStart == nil { NSCursor.arrow.set() }
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { v in
                                let start = dragStart ?? SidebarWidth.resolved(width)
                                dragStart = start
                                width = Double(SidebarWidth.clamp(start + v.translation.width))
                                NSCursor.resizeLeftRight.set()
                            }
                            .onEnded { _ in
                                dragStart = nil
                                if !hovering { NSCursor.arrow.set() }
                            }
                    )
                    .onTapGesture(count: 2) { width = 0 }   // back to the width that fits
            )
            .zIndex(1)
            .accessibilityElement()
            .accessibilityLabel(L("Sidebar width"))
            .accessibilityValue("\(Int(SidebarWidth.clamp(CGFloat(width))))")
            .accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: width = Double(SidebarWidth.clamp(CGFloat(width) + 20))
                case .decrement: width = Double(SidebarWidth.clamp(CGFloat(width) - 20))
                @unknown default: break
                }
            }
    }
}

// MARK: - Appearance switch

/// Match system / Light / Dark, beside "Settings" at the bottom of the sidebar (the same setting as
/// Settings › General › Appearance, saved at once).
struct AppearanceSwitch: View {
    var settings: SettingsModel?
    @AppStorage private var stored: String
    @Environment(\.palette) private var p

    init(settings: SettingsModel?, defaults: UserDefaults = L10n.defaults) {
        self.settings = settings
        _stored = AppStorage(wrappedValue: AppAppearance.system.rawValue, SettingsKey.appearance, store: defaults)
    }

    /// Order shown, left to right.
    static let order: [AppAppearance] = [.system, .light, .dark]

    var body: some View {
        let current = AppAppearance(rawValue: stored) ?? .system
        HStack(spacing: 2) {
            ForEach(Self.order, id: \.self) { a in
                let on = a == current
                Button { choose(a) } label: {
                    Image(systemName: Self.icon(a))
                        .font(.system(size: 11, weight: .medium))
                        // Same language as the selected sidebar item: accent icon on accentSoft, so the
                        // choice reads by colour, not only by a faint fill.
                        .foregroundColor(on ? p.accent : p.muted)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 3).fill(on ? p.accentSoft : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
                .help(Self.title(a))
                .accessibilityLabel(Self.title(a))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Appearance"))
    }

    private func choose(_ a: AppAppearance) {
        // Through the Settings model when there is one (it saves at once and keeps the popup in
        // step); otherwise straight to the defaults.
        // The draft is loaded once at launch; pick up what onboarding or the menu bar saved since,
        // or a click that matches the stale draft value would be dropped as "no change".
        if let settings {
            settings.adoptSaved([SettingsKey.appearance])
            settings.appearance = a
        } else {
            stored = a.rawValue
        }
    }

    static func icon(_ a: AppAppearance) -> String {
        switch a {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    static func title(_ a: AppAppearance) -> String {
        switch a {
        case .system: return L("Match system")
        case .light: return L("Light")
        case .dark: return L("Dark")
        }
    }
}
