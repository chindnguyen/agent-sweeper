import SwiftUI

/// A Running page (SPEC §15.4): header with filter, group-by and Refresh; page summary; group cards
/// (by session, repo or none) with a table; the action bar with "Stop N processes…".
struct RunningPageView: View {
    @ObservedObject var store: SweeperStore
    let page: RunningPage
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        content
            .onAppear { if !isSnapshot { store.runningPageShown(page) }; store.seedRunningGroupDefaults(page) }
            .onChange(of: page) { if !isSnapshot { store.runningPageShown($0) }; store.seedRunningGroupDefaults($0) }
            .onChange(of: store.runningGroups(page).map(\.id)) { _ in store.seedRunningGroupDefaults(page) }
            .onDisappear { store.runningPageHidden() }
            .alert(store.reopenApp.map { L("Quit and reopen \($0.displayName)?") } ?? "",
                   isPresented: Binding(get: { store.reopenApp != nil }, set: { if !$0 { store.reopenApp = nil } }),
                   presenting: store.reopenApp) { app in
                Button(L("Quit and reopen")) { store.confirmReopen(app) }
                Button(L("Cancel"), role: .cancel) { store.reopenApp = nil }
            } message: { _ in
                Text(L("It quits as with ⌘Q, then opens again. Its chats and the agent sessions it runs stop and come back when it opens; a task a session is doing right now is interrupted."))
            }
    }

    @ViewBuilder private var content: some View {
        let items = store.runningItems(page)
        let state = store.runningPage(page)
        let groups = store.runningGroups(page)
        let counts = CategoryGrouping.counts(items)
        let selected = store.selectedRunning(page)
        // The Docker page waits for its own read: the other pages' reads never ask Docker.
        let loading = store.running == nil || (page == .docker && store.running?.docker == nil)

        VStack(spacing: 0) {
            PageHeader(title: page.title,
                       subtitle: loading ? L("Reading what runs…") : RunningCopy.subtitle(page, state: store.running, now: store.now()),
                       progress: store.isReadingRunning && loading ? 0.5 : nil) {
                if !loading, let at = store.running?.at {
                    ScanStamp(text: RunningCopy.updated(at, now: store.now()), help: Fmt.dayTime(at, now: store.now()))
                }
                Button(L("Refresh")) { store.reopenNote = nil; store.refreshRunning(docker: page == .docker) }
                    .buttonStyle(.sweep(.secondary))
                    .disabled(store.isReadingRunning || store.isCleaning)
            }

            ActionScroll(padding: EdgeInsets(top: 24, leading: 24, bottom: 16, trailing: 24), spacing: 12) {
                if let r = store.runningReport {
                    StopReportBanner(report: r, stillRunning: store.stillRunning.count,
                                     onForceStop: { store.requestForceStop() }, onClose: { store.runningReport = nil })
                }
                if store.isReopening {
                    Banner(kind: .info, text: L("Waiting for the app to quit…"))
                } else if let note = store.reopenNote {
                    Banner(kind: store.reopenFailed ? .warning : .info, text: note)
                }
                if page == .sessions {
                    ForEach((store.running?.heavy ?? nil) ?? []) { g in Banner(kind: .warning, text: g.title + " · " + g.detail) }
                }
                if let why = store.running?.problem, page == .docker {
                    Banner(kind: .warning, text: why)
                }
                if page == .docker, case .notRunning? = store.running?.docker {
                    Banner(kind: .info, text: L("Docker is not running. Nothing to stop here."))
                }
                PageSummaryView(state: PageSummaryBuilder.build(category: .processes, items: items, scanning: loading)) { action in
                    store.applySummaryAction(action, in: page)
                }
                ListToolbar(allExpanded: groups.isEmpty ? nil : state.allExpanded(groups),
                            onToggleAll: { let all = state.allExpanded(groups); store.updateRunning(page) { $0.setCollapsed(groups, all) } }) {
                    FilterBar(segments: ItemFilter.runningSegments.map { FilterSegment(id: $0, title: $0.title, count: counts[$0] ?? 0) },
                              selection: Binding(get: { state.filter }, set: { f in store.updateRunning(page) { $0.filter = f } }))
                } groupBy: {
                    SelectMenu(options: page.groupOptions.map { ($0, $0.title) },
                               selection: Binding(get: { state.groupBy }, set: { g in store.updateRunning(page) { $0.groupBy = g } }))
                }
                if groups.isEmpty && loading {
                    HStack(spacing: 8) {
                        Spinner(size: 12)
                        Text(L("Reading what runs…")).font(Typo.body).foregroundColor(p.accent)
                    }
                    .padding(.vertical, 20)
                } else if groups.isEmpty {
                    Text(items.isEmpty ? emptyText : L("Nothing matches this filter."))
                        .font(Typo.body).foregroundColor(p.secondary).padding(.vertical, 20)
                }
                ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                    RunningGroupSection(store: store, page: page, group: g, index: i, state: state)
                }
            } bar: {
                let ram = StopModel(items: selected).ramBytes
                (Text(L("Selected \(selected.count)")).font(Typo.bodySemibold)
                 + Text(page == .docker ? "" : " · " + L("\(Fmt.bytes(ram)) RAM")).font(Typo.body))
                    .foregroundColor(p.text)
                    .monospacedDigit()
                Spacer()
                let model = StopModel(items: selected)
                Button(stopTitle(model)) { store.requestStop(page) }
                    .buttonStyle(.sweep(.primary))
                    .disabled(model.items.isEmpty || store.isCleaning)
                // No .keyboardShortcut(.defaultAction): Return never starts a stop.
            }
        }
    }

    private var emptyText: String {
        switch page {
        case .sessions: return L("No agent session or task is running.")
        case .mcp: return L("No MCP server is running.")
        case .dev: return L("No dev server is running.")
        case .docker: return L("No Docker stack tied to your projects is running.")
        }
    }

    private func stopTitle(_ m: StopModel) -> String {
        if m.isDocker { return m.containerCount == 1 ? L("Stop 1 container…") : L("Stop \(m.containerCount) containers…") }
        return m.items.count == 1 ? L("Stop 1 process…") : L("Stop \(m.items.count) processes…")
    }
}

/// One group card: a session, an agent app, the orphans, or a repo.
struct RunningGroupSection: View {
    @ObservedObject var store: SweeperStore
    let page: RunningPage
    let group: DisplayGroup
    let index: Int
    let state: RunningPageState
    @Environment(\.palette) private var p

    private var columns: [(String, CGFloat, Alignment)] {
        page == .docker
            ? [(L("Stack"), 0.6, .leading), (L("Containers"), 0.16, .trailing), (L("Safety"), 0.24, .leading)]
            : [(L("Process"), 0.56, .leading), (L("CPU 1 h"), 0.12, .trailing), (L("RAM"), 0.12, .trailing),
               (L("Safety"), 0.2, .leading)]
    }

    var body: some View {
        let collapsed = state.isCollapsed(group, at: index)
        let time = RunningCopy.groupTime(group)
        GroupCard(icon: icon, iconMuted: !group.hasSelectable, title: group.title, chip: nil, status: time ?? group.status,
                  statusUppercase: time == nil,
                  meta: meta, amount: page == .docker ? RunningCopy.stacks(group.allItems.count) : Fmt.bytes(groupBytes),
                  badge: group.badge, check: state.selection.state(of: group), checkDisabled: !group.hasSelectable,
                  collapsed: collapsed,
                  onToggleCollapse: { store.updateRunning(page) { $0.collapsed[group.id] = !collapsed } },
                  onToggleCheck: { store.updateRunning(page) { $0.selection.toggle(group: group) } }) {
            table
        }
    }

    /// A session's RSS already holds its children: count each process once.
    private var groupBytes: Int64 { RunningState.heldBytes(group.allItems) }

    private var icon: String {
        if group.id == RunningGrouping.orphanID { return "point.3.connected.trianglepath.dotted" }
        if group.id.hasPrefix("session:") { return "terminal" }
        if group.id.hasPrefix("agent:") { return "app.badge" }
        return group.kind == .noRepo ? Icons.noRepo : (page == .docker ? page.icon : Icons.repo)
    }

    private var meta: [MetaPart] {
        guard let s = group.subtitle else { return [] }
        return s.components(separatedBy: " · ").map { part in
            part.hasPrefix("~") || part.hasPrefix("/") ? .path(part) : .text(part)
        }
    }

    private var table: some View {
        VStack(spacing: 0) {
            ColumnsLayout(leading: ColumnsLayout.rowLeading, fractions: columns.map(\.1)) {
                Color.clear.frame(height: 1)
                ForEach(Array(columns.enumerated()), id: \.offset) { i, col in
                    ColumnHeader(title: col.0, alignment: col.2 == .trailing ? .trailing : .leading)
                        .padding(.leading, i == 0 ? 0 : 12)
                        .padding(.trailing, 12)
                        .frame(maxWidth: .infinity, alignment: col.2)
                }
            }
            .padding(.vertical, 6)
            .background(p.panel)
            .overlay(alignment: .bottom) { Rule(color: p.border) }

            ForEach(Array(group.rows.enumerated()), id: \.element.id) { i, item in
                row(item)
                if i < group.rows.count - 1 { Rule(color: p.line) }
            }
            if group.id.hasPrefix("session:") {
                Rule(color: p.line)
                Text(L("Not affected when stopped: files on disk, the session's transcript."))
                    .font(Typo.small).foregroundColor(p.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, ColumnsLayout.rowLeading).padding(.trailing, 14).padding(.vertical, 8)
            }
        }
    }

    private func row(_ item: CleanItem) -> some View {
        let on = state.selection.contains(item)
        return ColumnsLayout(leading: ColumnsLayout.rowLeading, fractions: columns.map(\.1)) {
            CheckBox(state: on ? .on : .off, disabled: !item.isSelectable, label: item.title) {
                store.updateRunning(page) { $0.selection.toggle(item) }
            }
            .frame(width: ColumnsLayout.iconWidth)
            .padding(.leading, ColumnsLayout.leadingWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            name(item)
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            if page == .docker {
                Text("\(item.docker?.containerIDs.count ?? 0)").font(Typo.body).monospacedDigit().foregroundColor(p.text)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Text(RunningCopy.cpu(item.process?.cpuLastHour)).font(Typo.body).monospacedDigit().foregroundColor(p.text)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .trailing)
                Text(Fmt.bytes(item.bytes)).font(Typo.body).monospacedDigit().foregroundColor(p.text)
                    .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .trailing)
            }
            SafetyBadge(safety: item.safety, text: RunningCopy.badge(item))
                .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .background(on ? p.accentBg : Color.clear)
        .contentShape(Rectangle())
        .hoverHighlight()
        .onTapGesture { if item.isSelectable { store.updateRunning(page) { $0.selection.toggle(item) } } }
        .help(item.process?.command ?? item.docker?.workingDir ?? "")
        .accessibilityElement(children: .contain)
    }

    private func name(_ item: CleanItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(item.title).font(Typo.mono(12)).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                let kind = RunningCopy.kind(item)
                if !kind.isEmpty { Badge(text: kind, fg: p.body, bg: p.control).fixedSize() }
                if let link = item.process?.openLink {
                    Button(L("Open in \(link.app)")) { store.openSession(link) }
                        .buttonStyle(.plain).font(Typo.small).foregroundColor(p.accent).pointer()
                        .fixedSize()
                        .help(L("Opens this session in \(link.app). Nothing is sent to it."))
                }
            }
            Text(RunningCopy.detail(item)).font(Typo.small).foregroundColor(p.secondary).lineLimit(1).truncationMode(.tail)
            if let origin = item.process.flatMap({ MCPOrigin.of($0, home: store.provider.displayHome) }) { originView(origin) }
        }
    }

    /// Where an MCP server is declared and how to get rid of it (SPEC §15.2 c).
    private func originView(_ o: MCPOrigin) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(o.text + " " + o.advice).font(Typo.small).foregroundColor(p.body)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if !o.paths.isEmpty {
                    LinkButton(title: L("Show in Finder")) { store.revealInFinder(o.paths) }
                }
                if let command = o.command {
                    LinkButton(title: L("Copy the removal command")) { store.copyPath(command) }
                        .help(command)
                }
            }
        }
        .padding(.top, 2)
    }
}

/// The result of a stop, with "Force stop…" for processes that ignored SIGTERM.
struct StopReportBanner: View {
    @Environment(\.palette) private var p
    let report: CleanReport
    let stillRunning: Int
    var onForceStop: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: report.failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
                .foregroundColor(report.failed > 0 ? p.danger : p.safe)
            VStack(alignment: .leading, spacing: 4) {
                Text(report.summary).font(Typo.bodySemibold).foregroundColor(p.text)
                ForEach(report.notes, id: \.self) { n in
                    Text(n).font(Typo.small).foregroundColor(p.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            if stillRunning > 0 {
                Button(stillRunning == 1 ? L("Force stop 1…") : L("Force stop \(stillRunning)…"), action: onForceStop)
                    .buttonStyle(.sweep(.danger))
            }
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain)
                .pointer()
                .foregroundColor(p.secondary)
                .accessibilityLabel(L("Close"))
        }
        .padding(12)
        .resultCard(failed: report.failed > 0)
    }
}
