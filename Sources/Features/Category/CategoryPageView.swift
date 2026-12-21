import SwiftUI

/// Screens 2 and 8–12: header with rescan, banners, page summary, filter, Expand all and group-by right
/// above the groups, group cards (the first 3 open), footer.
struct CategoryPageView: View {
    @ObservedObject var store: SweeperStore
    let category: Category
    @Environment(\.palette) private var p

    var body: some View {
        if category.isUserFiles && !store.isEnabled(category) {
            UserFilesOffView(store: store, category: category)
        } else {
            ScrollViewReader { proxy in
                page
                    .onAppear { store.ensureScanned(category); store.seedGroupDefaults(category) }
                    .onChange(of: category) { store.ensureScanned($0); store.seedGroupDefaults($0) }
                    .onChange(of: store.groups(category).map(\.id)) { _ in store.seedGroupDefaults(category) }
                    // A row opened from Fast growth or a growth notice: scroll to it once it is laid out.
                    .onAppear { scrollToTarget(proxy) }
                    .onChange(of: store.scrollTarget) { _ in scrollToTarget(proxy) }
                    .onChange(of: category) { _ in scrollToTarget(proxy) }
                    .onChange(of: store.isPending(category)) { _ in scrollToTarget(proxy) }
                    .onChange(of: store.scannedAt[category]) { _ in scrollToTarget(proxy) }
                    .onChange(of: store.isScanning) { _ in scrollToTarget(proxy) }
            }
        }
    }

    private func scrollToTarget(_ proxy: ScrollViewProxy) {
        guard let t = store.scrollTarget, t.category == category else { return }
        guard store.scan(category).items.contains(where: { $0.id == t.itemID }) else {
            // The whole scan is in and the item is gone (cleaned since it grew): nothing to scroll to.
            // Until then the page says it will open the item when the scan lists it.
            if !store.awaitsScan(category) { store.scrollTarget = nil }
            return
        }
        // The scan may have arrived after the click: open the group now, then scroll after this layout pass.
        store.reveal(itemID: t.itemID, in: category)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard store.scrollTarget == t else { return }
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(GroupSection.anchor(t.itemID), anchor: .center) }
            store.scrollTarget = nil
        }
    }

    @ViewBuilder private var page: some View {
        let scan = store.scan(category)
        let page = store.page(category)
        let groups = store.groups(category)
        let counts = CategoryGrouping.counts(scan.items)
        let selected = store.selectedItems(category)
        let pending = store.isPending(category)
        let scanNote = CategoryCopy.scanNote(scannedAt: store.scannedAt[category],
                                             changed: store.changed[category] != nil, now: store.now())

        VStack(spacing: 0) {
            PageHeader(title: CategoryCopy.title(category),
                       subtitle: pending ? L("Scanning this category…") : CategoryCopy.subtitle(category, items: scan.items),
                       progress: pending ? store.headerProgress : nil,
                       subtitleHelp: pending ? nil : CategoryCopy.subtitleDetail(category, items: scan.items)) {
                if let scanNote, !pending, let at = store.scannedAt[category] {
                    ScanStamp(text: scanNote.text, stale: scanNote.stale, help: Fmt.dayTime(at, now: store.now()))
                }
                RescanButton(store: store)
            }

            ActionScroll(padding: EdgeInsets(top: 24, leading: 24, bottom: 16, trailing: 24), spacing: 12) {
                if let progress = store.cleanProgress {
                    CleanProgressCard(progress: progress)
                } else if let r = store.report {
                    ReportBanner(report: r) { store.report = nil }
                }
                if let why = scan.problem {
                    Banner(kind: .danger, text: why + " " + L("Rescan to try again."))
                }
                // Warnings and notes sit at the top, above the summary (DESIGN §4).
                if let b = CategoryCopy.banner(category, items: scan.items) { Banner(kind: b.0, text: b.1) }
                if let b = CategoryCopy.runningBanner(category, items: scan.items) { Banner(kind: .info, text: b) }
                if let t = store.scrollTarget, t.category == category, !t.title.isEmpty,
                   !scan.items.contains(where: { $0.id == t.itemID }), store.awaitsScan(category) {
                    Banner(kind: .info, text: L("\(t.title) opens here when the scan finishes."))
                }
                PageSummaryView(state: PageSummaryBuilder.build(category: category, items: scan.items, scanning: pending,
                                                                history: store.history, now: store.now())) { action in
                    store.applySummaryAction(action, in: category)
                }
                // Filter and grouping sit right above the list they act on (DESIGN §4).
                ListToolbar(allExpanded: groups.isEmpty ? nil : page.allExpanded(groups),
                            onToggleAll: { let all = page.allExpanded(groups); store.update(category) { $0.setCollapsed(groups, all) } }) {
                    FilterBar(segments: ItemFilter.segments(for: category, items: scan.items).map { FilterSegment(id: $0, title: $0.title, count: counts[$0] ?? 0) },
                              selection: Binding(get: { page.filter }, set: { f in store.update(category) { $0.filter = f } }))
                } groupBy: {
                    SelectMenu(options: GroupBy.options(for: category).map { ($0, $0.title(for: category)) },
                               selection: Binding(get: { page.groupBy }, set: { g in store.update(category) { $0.groupBy = g } }))
                }
                if groups.isEmpty && pending {
                    HStack(spacing: 8) {
                        Spinner(size: 12)
                        Text(L("Scanning…")).font(Typo.body).foregroundColor(p.accent)
                    }
                    .padding(.vertical, 20)
                } else if groups.isEmpty && scan.problem == nil {
                    Text(scan.items.isEmpty ? L("Nothing found.") : L("Nothing matches this filter."))
                        .font(Typo.body).foregroundColor(p.secondary).padding(.vertical, 20)
                }
                Group {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                        GroupSection(store: store, category: category, group: g, index: i, scan: scan, page: page)
                    }
                }
                // Previous results stay readable but faded, and cannot be acted on until the scan ends.
                .opacity(pending ? 0.45 : 1)
                .allowsHitTesting(!pending)
            } bar: {
                let bytes = selected.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
                (Text(L("Selected \(selected.count)")).font(Typo.bodySemibold)
                 + Text(" · " + (category == .worktrees ? "\(selected.count) \(CategoryCopy.unit(category, selected.count))" : Fmt.bytes(bytes))).font(Typo.body))
                    .foregroundColor(p.text)
                    .monospacedDigit()
                Spacer()
                Button(L("Show in Finder")) { store.revealInFinder(selected.map(\.path)) }
                    .buttonStyle(.sweep(.secondary))
                    .disabled(selected.isEmpty)
                let action = FooterAction.make(category: category, selected: selected)
                Button(action.title) { store.requestClean(category) }
                    .buttonStyle(.sweep(action.style == .danger ? .danger : .primary))
                    .disabled(selected.isEmpty || store.isCleaning || pending)
                // Deliberately no .keyboardShortcut(.defaultAction): Return never starts a clean.
            }
        }
    }
}

/// One group card with its table.
struct GroupSection: View {
    @ObservedObject var store: SweeperStore
    let category: Category
    let group: DisplayGroup
    let index: Int
    let scan: CategoryScan
    let page: PageState
    @Environment(\.palette) private var p

    var body: some View {
        let collapsed = page.isCollapsed(group, at: index)
        GroupCard(icon: icon, iconMuted: !group.hasSelectable, title: group.title, chip: group.repo?.branch,
                  status: group.status, meta: meta, amount: CategoryCopy.groupAmount(category, group), badge: group.badge,
                  check: page.selection.state(of: group), checkDisabled: !group.hasSelectable, collapsed: collapsed,
                  onToggleCollapse: { store.update(category) { $0.collapsed[group.id] = !collapsed } },
                  onToggleCheck: { store.update(category) { $0.selection.toggle(group: group) } },
                  onLink: link) {
            table
        }
    }

    private var icon: String {
        switch group.kind {
        case .repo: return Icons.repo
        case .folder: return Icons.folder
        case .noRepo: return group.hasSelectable ? Icons.folder : Icons.noRepo
        case .flat: return Icons.category(category)
        }
    }

    private var meta: [MetaPart] {
        if let repo = group.repo {
            var m: [MetaPart] = [.path(repo.path)]
            if let r = repo.remoteDisplay { m.append(.remote(r, id: "remote")) }
            m.append(.link(L("Show in Finder"), external: false, id: "finder"))
            if let note = group.subtitle { m.append(.text(note)) }
            return m
        }
        guard let s = group.subtitle else { return [] }
        return s.components(separatedBy: " · ").map { part in
            part.hasPrefix("~") || part.hasPrefix("/") || part.hasPrefix(".") ? .path(part) : .text(part)
        }
    }

    private func link(_ id: String) {
        guard let repo = group.repo else { return }
        if id == "remote", let r = repo.remoteDisplay { store.openRemote(r) }
        if id == "finder" { store.revealInFinder([repo.path]) }
    }

    /// Scroll anchor of an item's row (`CategoryPageView` scrolls to it after `SweeperStore.focus`).
    static func anchor(_ itemID: String) -> String { "row:" + itemID }

    // MARK: Table

    private var columns: [(CategoryCopy.Column, CGFloat)] { CategoryCopy.columns(category) }

    private var table: some View {
        let expanded = page.expanded.contains(group.id)
        let shown = expanded ? group.rows : Array(group.rows.prefix(PageState.rowLimit))
        let hidden = group.rows.count - shown.count
        return VStack(spacing: 0) {
            ColumnsLayout(leading: ColumnsLayout.rowLeading, fractions: columns.map(\.1)) {
                Color.clear.frame(height: 1)
                ForEach(Array(columns.enumerated()), id: \.offset) { i, col in
                    SortableColumnHeader(title: CategoryCopy.columnTitle(col.0, category),
                                         alignment: col.0 == .size ? .trailing : .leading,
                                         sortAscending: page.sort.column == col.0 ? page.sort.ascending : nil) {
                        store.update(category) { $0.sort = ColumnSort.next(after: $0.sort, clicking: col.0) }
                    }
                    .padding(.leading, i == 0 ? 0 : 12)
                    .padding(.trailing, 12)
                }
            }
            .padding(.vertical, 6)
            .background(p.panel)
            .overlay(alignment: .bottom) { Rule(color: p.border) }

            ForEach(Array(shown.enumerated()), id: \.element.id) { i, item in
                rowWithDetail(item).id(Self.anchor(item.id))
                if i < shown.count - 1 { Rule(color: p.line) }
            }
            if hidden > 0 {
                Rule(color: p.line)
                Button { store.update(category) { $0.expanded.insert(group.id) } } label: {
                    Text(CategoryCopy.moreRows(category, hidden: hidden, group: group))
                        .font(Typo.small).foregroundColor(p.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, ColumnsLayout.rowLeading).padding(.trailing, 14).padding(.top, 8).padding(.bottom, 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointer()
            }
            if let line = CategoryCopy.filteredOutLine(group) {
                Rule(color: p.line)
                HStack(spacing: 10) {
                    Text(line).font(Typo.small).foregroundColor(p.muted)
                    Button { store.update(category) { $0.filter = .all } } label: {
                        Text(L("Show all")).font(Typo.small).foregroundColor(p.accent)
                    }
                    .buttonStyle(.plain)
                    .pointer()
                    Spacer(minLength: 0)
                }
                .padding(.leading, ColumnsLayout.rowLeading).padding(.trailing, 14).padding(.top, 8).padding(.bottom, 10)
            }
        }
    }

    /// A row plus, when opened, its detail panel. Clicking the row opens or closes the panel; the
    /// checkbox (and the panel's Select button) is how an item gets selected.
    private func rowWithDetail(_ item: CleanItem) -> some View {
        let on = page.selection.contains(item)
        let open = page.detail == item.id
        let highlighted = store.highlighted == item.id
        return VStack(spacing: 0) {
            row(item, open: open)
            if open {
                ItemDetailPanel(item: item,
                                detail: ItemDetail.make(item, detail: scan.details[item.id], home: store.provider.displayHome),
                                selected: on,
                                onToggleSelect: { store.update(category) { $0.selection.toggle(item) } },
                                onReveal: { store.revealInFinder([item.path]) },
                                onCopyPath: { store.copyPath(item.path) },
                                growth: store.growthHistory(item.id),
                                onRevealFile: { store.revealInFinder([$0]) },
                                onErase: item.canErase ? { store.requestErase(item) } : nil,
                                eraseDisabled: store.isCleaning)
            }
        }
        // An open row stands out from its neighbours: a lifted background, an accent bar on the
        // leading edge and a hairline frame (selected rows keep their accent tint underneath).
        // A row opened from a growth notice is tinted for a few seconds.
        .background(on || highlighted ? p.accentBg : (open ? p.line : Color.clear))
        .animation(.easeOut(duration: 0.6), value: highlighted)
        .overlay(alignment: .leading) {
            if open || highlighted { Rectangle().fill(p.accent).frame(width: 3) }
        }
        .overlay {
            if open { Rectangle().strokeBorder(p.accentBorder, lineWidth: 1) }
        }
        .zIndex(open ? 1 : 0)
    }

    private func row(_ item: CleanItem, open: Bool) -> some View {
        let on = page.selection.contains(item)
        return ColumnsLayout(leading: ColumnsLayout.rowLeading, fractions: columns.map(\.1)) {
            CheckBox(state: on ? .on : .off, disabled: !item.isSelectable, label: item.title) {
                store.update(category) { $0.selection.toggle(item) }
            }
            .frame(width: ColumnsLayout.iconWidth)
            .padding(.leading, ColumnsLayout.leadingWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(columns.enumerated()), id: \.offset) { i, col in
                cell(col.0, item)
                    .padding(.leading, i == 0 ? 0 : 12)
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, alignment: col.0 == .size ? .trailing : .leading)
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .trailing) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(open ? p.accent : p.muted)
                .rotationEffect(.degrees(open ? 0 : -90))
                .padding(.trailing, 14)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .hoverHighlight()
        .onTapGesture { store.update(category) { $0.detail = open ? nil : item.id } }
        .pointer()
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: open ? L("Hide details") : L("Show details")) {
            store.update(category) { $0.detail = open ? nil : item.id }
        }
    }

    @ViewBuilder private func cell(_ col: CategoryCopy.Column, _ item: CleanItem) -> some View {
        switch col {
        case .name:
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(item.title).font(Typo.body).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                        if let tag = item.tag { Badge(text: tag, fg: p.body, bg: p.control).fixedSize() }
                        if category == .simulators { simulatorBadges(item) }
                        if let f = store.growth.finding(for: item.id) {
                            GrowthPill(text: GrowthCopy.label(f), flagged: true)
                                .help(L("Grew \(Fmt.bytes(f.delta)) recently"))
                        }
                    }
                    let detail = RowLine.detail(item, detail: scan.details[item.id] ?? SimulatorUsageCopy.rowLine(item),
                                                home: store.provider.displayHome,
                                                reasonColumn: CategoryCopy.columns(category).contains { $0.0 == .reason })
                    if !detail.isEmpty {
                        Text(detail)
                            .font(category == .worktrees ? Typo.mono(11) : Typo.small)
                            .foregroundColor(p.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if item.canShutDown { shutdownControls(item) }
            }
        case .reason:
            Text(item.reason).font(Typo.body).foregroundColor(p.text).lineLimit(1)
        case .size:
            Text(Fmt.bytes(item.bytes)).font(Typo.body).monospacedDigit().foregroundColor(p.text).lineLimit(1)
        case .lastUsed:
            Text(Fmt.relative(item.lastUsed)).font(Typo.body).foregroundColor(p.text).lineLimit(1)
        case .idle:
            Text(Fmt.idle(item.lastUsed)).font(Typo.body).foregroundColor(p.text).lineLimit(1)
        case .safety:
            SafetyBadge(safety: item.safety, text: rowBadge(item))
        }
    }

    /// SPEC §5.2: "×2" when other simulators share the name (the tooltip says whether they differ by
    /// runtime), and "Large" on a kept simulator of 5 GB or more (Erase data… frees it).
    @ViewBuilder private func simulatorBadges(_ item: CleanItem) -> some View {
        let copies = SimulatorUsageCopy.sameName(item, in: scan.items)
        if copies.count > 1 {
            Badge(text: "×\(copies.count)", fg: p.body, bg: p.control).fixedSize()
                .help(SimulatorUsageCopy.sameNameHelp(copies))
        }
        if item.isLargeKeptSimulator {
            Badge(text: L("Large"), fg: p.review, bg: p.reviewBg).fixedSize()
                .help(item.canErase ? L("Kept, and it takes \(Fmt.bytes(item.bytes)). Open the row and choose Erase data… to free the space and keep the device.")
                                    : L("Kept, and it takes \(Fmt.bytes(item.bytes))."))
        }
    }

    /// Booted simulator rows: "No tool holding it" label + "Shut down…". The button opens its own
    /// sheet; it never touches the selection (kept rows stay unselectable).
    @ViewBuilder private func shutdownControls(_ item: CleanItem) -> some View {
        if item.simulator?.isUnheld == true {
            Badge(text: L("Unheld"), fg: p.review, bg: p.reviewBg)
                .help(L("Running · no tool holding it"))
        }
        Button(L("Shut down…")) { store.requestShutdown([item]) }
            .buttonStyle(.sweep(.secondary))
            .disabled(store.isCleaning)
            .fixedSize()
    }

    /// Kept rows show their short reason ("In use", "Claude is open") when it fits; worktrees
    /// have a status column, so they keep "Kept".
    private func rowBadge(_ item: CleanItem) -> String? {
        guard item.safety == .keep, category != .worktrees, item.reason.count <= 16 else { return nil }
        return item.reason
    }
}
