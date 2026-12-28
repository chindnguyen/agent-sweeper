import SwiftUI

/// Presents the right sheet for the store's pending `ConfirmModel`.
/// Cancel is the cancel action (Esc); no button carries `.defaultAction`, so Return never deletes.
struct ConfirmSheetHost: View {
    @ObservedObject var store: SweeperStore

    var body: some View {
        if let model = store.confirm {
            ConfirmSheet(model: model, home: store.provider.displayHome, scans: store.scans,
                         onCancel: { store.cancelConfirm() },
                         onConfirm: { acked in
                             store.confirm?.acknowledged = acked
                             store.runConfirmed()
                         })
        }
    }
}

struct ConfirmSheet: View {
    @State private var model: ConfirmModel
    let home: String
    let scans: [Category: CategoryScan]
    var onCancel: () -> Void
    var onConfirm: (Set<Acknowledgement>) -> Void

    init(model: ConfirmModel, home: String, scans: [Category: CategoryScan],
         onCancel: @escaping () -> Void, onConfirm: @escaping (Set<Acknowledgement>) -> Void) {
        _model = State(initialValue: model)
        self.home = home
        self.scans = scans
        self.onCancel = onCancel
        self.onConfirm = onConfirm
    }

    var body: some View {
        switch model.kind {
        case .bulk: BulkConfirmView(model: $model, home: home, scans: scans, onCancel: onCancel, onConfirm: { onConfirm(model.acknowledged) })
        case .simulators: SimulatorConfirmView(model: $model, scans: scans, onCancel: onCancel, onConfirm: { onConfirm(model.acknowledged) })
        case .agentData: AgentConfirmView(model: $model, home: home, scans: scans, onCancel: onCancel, onConfirm: { onConfirm(model.acknowledged) })
        }
    }
}

/// Cancel (focused look, Esc) + the destructive button (enabled only when every gate is ticked).
struct ConfirmButtons: View {
    let model: ConfirmModel
    let style: ButtonKind
    var onCancel: () -> Void
    var onConfirm: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            Button(L("Cancel"), action: onCancel)
                .buttonStyle(.sweep(.secondary, focusRing: true))
                .keyboardShortcut(.cancelAction)
            Button(model.confirmTitle) { if model.canConfirm { onConfirm() } }
                .buttonStyle(.sweep(style))
                .disabled(!model.canConfirm)
        }
        .padding(.top, 4)
    }
}

private func mergedHints(_ scans: [Category: CategoryScan]) -> [String: FolderHint] {
    scans.values.reduce(into: [:]) { $0.merge($1.folderHints) { a, _ in a } }
}

private func mergedRepos(_ scans: [Category: CategoryScan]) -> [String: RepoInfo] {
    scans.values.reduce(into: [:]) { $0.merge($1.repos) { a, _ in a } }
}

// MARK: - Screen 3: bulk clean grouped by consequence

struct BulkConfirmView: View {
    @Binding var model: ConfirmModel
    let home: String
    let scans: [Category: CategoryScan]
    var onCancel: () -> Void
    var onConfirm: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        let n = model.items.count
        SheetChrome(width: 580) {
            SheetHeader(title: L("Clean \(n) item\(n == 1 ? "" : "s") · \(Fmt.bytes(model.totalBytes))?"),
                        subtitle: L("Each item is checked again right before cleaning: anything just used, or whose app is open, is skipped."))
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle").font(.system(size: 13)).foregroundColor(p.safe)
                Text(model.reclaimLine).font(Typo.bodySemibold).foregroundColor(p.safe)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.bulkSections(home: home, folderHints: mergedHints(scans), repos: mergedRepos(scans))) { section in
                    let tinted = section.consequence == .trash
                    HStack {
                        Text(section.consequence.header)
                        Spacer()
                        Text(Fmt.bytes(section.bytes))
                    }
                    .font(Typo.sans(11, .bold))
                    .tracking(0.2)
                    .foregroundColor(tinted ? p.accent : p.secondary)
                    .padding(.top, 8).padding(.bottom, 2)
                    ForEach(section.lines) { line in
                        HStack(spacing: 12) {
                            Image(systemName: Icons.category(line.category))
                                .font(.system(size: 13))
                                .foregroundColor(tinted ? p.accent : p.secondary)
                                .frame(width: 32, height: 32)
                                .background(RoundedRectangle(cornerRadius: 3).fill(tinted ? p.accentBg : p.line))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.title).font(Typo.bodySemibold).foregroundColor(p.text).lineLimit(1)
                                Text(line.subtitle).font(Typo.small).foregroundColor(p.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Fmt.bytes(line.bytes)).font(Typo.body).monospacedDigit().foregroundColor(p.text)
                                Text(section.consequence.note(branches: model.branchFate)).font(Typo.sans(11, .semibold)).foregroundColor(tinted ? p.accent : p.secondary)
                            }
                            .fixedSize()
                        }
                        .padding(.vertical, 9)
                        .overlay(alignment: .bottom) { Rule(color: p.line) }
                    }
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle").font(.system(size: 13)).foregroundColor(p.secondary)
                Text(model.bulkNote).font(Typo.small).foregroundColor(p.body).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 3).fill(p.panel))
            ForEach([model.localFilesWarning, model.cloudWarning].compactMap { $0 }, id: \.self) { warning in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: Icons.warning).font(.system(size: 13)).foregroundColor(p.review)
                    Text(warning).font(Typo.small).foregroundColor(p.review).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 3).fill(p.warnBannerBg))
            }
            ConfirmButtons(model: model, style: .primary, onCancel: onCancel, onConfirm: onConfirm)
        }
    }
}

// MARK: - Screen 13: permanent simulator delete

struct SimulatorConfirmView: View {
    @Binding var model: ConfirmModel
    let scans: [Category: CategoryScan]
    var onCancel: () -> Void
    var onConfirm: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        let sims = model.items.filter { $0.action?.kind == .simctlDelete }
        let n = sims.count
        let scan = scans[.simulators]
        let repos = scan?.repos ?? [:]
        let byRepo = ItemGroup.byRepo(sims, repos: repos)
        let remaining = max(0, (scan?.items.count ?? n) - n)
        let repoNames = byRepo.compactMap { $0.repo?.name }
        let apps = installedApps(sims, details: scan?.details ?? [:])
        let ackBinding = Binding(get: { model.isOn(.permanentSimulatorDelete) }, set: { model.set(.permanentSimulatorDelete, $0) })

        SheetChrome(width: 600) {
            SheetHeader(icon: Icons.trash, iconColor: p.danger,
                        title: L("Permanently delete \(n) simulator\(n == 1 ? "" : "s")?"),
                        subtitle: L("This cannot be undone. Simulators do not go to the Trash."))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(byRepo) { g in
                    HStack(spacing: 8) {
                        Image(systemName: g.repo == nil ? Icons.noRepo : Icons.repo).font(.system(size: 12)).foregroundColor(p.secondary)
                        Text(g.title).font(Typo.sans(12, .bold)).foregroundColor(p.text)
                        if let b = g.repo?.branch {
                            Text(b).font(Typo.mono(11)).foregroundColor(p.accent)
                                .padding(.horizontal, 7).padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 3).fill(p.accentBg))
                        }
                        if let r = g.repo?.remoteDisplay { Text(r).font(Typo.small).foregroundColor(p.secondary).lineLimit(1) }
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .bottom) { Rule(color: p.dangerSheetLine) }
                    ForEach(g.items.prefix(8)) { item in
                        HStack(spacing: 10) {
                            (Text(item.title).font(Typo.bodySemibold).foregroundColor(p.text)
                             + Text(runtime(item, scan?.details ?? [:]).map { " · \($0) · " } ?? " · ").font(Typo.body).foregroundColor(p.secondary)
                             + Text(udidPrefix(item)).font(Typo.mono(11)).foregroundColor(p.secondary))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(Fmt.bytes(item.bytes)).font(Typo.body).monospacedDigit().foregroundColor(p.text)
                        }
                        .padding(.vertical, 7)
                        .overlay(alignment: .bottom) { Rule(color: p.dangerSheetLine) }
                    }
                    if g.items.count > 8 {
                        Text(L("+\(g.items.count - 8) more simulators")).font(Typo.small).foregroundColor(p.secondary)
                            .padding(.vertical, 7)
                    }
                }
                HStack {
                    Text(L("Total"))
                    Spacer()
                    Text(Fmt.bytes(model.totalBytes)).monospacedDigit()
                }
                .font(Typo.bodySemibold).foregroundColor(p.text)
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 14).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.dangerSheetBg))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.dangerSheetBorder, lineWidth: 1))

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Will be lost")).font(Typo.sans(12, .bold)).foregroundColor(p.danger)
                    BulletList(items: [
                        apps.isEmpty ? (n == 1 ? L("Apps installed in this simulator") : L("Apps installed in these \(n) simulators"))
                                     : L("\(apps.joined(separator: ", ")) installed in \(n) simulator\(n == 1 ? "" : "s")"),
                        L("Test data, screenshots, the simulator's keychain"),
                        L("Device settings (name, runtime)"),
                    ], dot: p.danger)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Not affected")).font(Typo.sans(12, .bold)).foregroundColor(p.safe)
                    BulletList(items: [
                        repoNames.isEmpty ? L("Code in your repos") : L("Code in repo \(repoNames.joined(separator: ", "))"),
                        L("Xcode and iOS runtimes"),
                        L("The other \(remaining) simulators"),
                    ], dot: p.safe)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            (Text(L("Command: ")).foregroundColor(p.secondary)
             + Text(" xcrun simctl delete ").font(Typo.mono(11)).foregroundColor(p.text)
             + Text(L(" for the \(n) UDIDs above. A simulator that is running at that moment is skipped.")).foregroundColor(p.secondary))
                .font(Typo.small)
                .fixedSize(horizontal: false, vertical: true)

            AckRow(text: model.ackText(.permanentSimulatorDelete), tint: .danger, isOn: ackBinding)
            if model.required.contains(.agentRelogin) {
                AckRow(text: model.ackText(.agentRelogin), tint: .review,
                       isOn: Binding(get: { model.isOn(.agentRelogin) }, set: { model.set(.agentRelogin, $0) }))
            }
            ConfirmButtons(model: model, style: .danger, onCancel: onCancel, onConfirm: onConfirm)
        }
    }

    private func udidPrefix(_ item: CleanItem) -> String {
        if case .simctlDelete(let udid) = item.action { return String(udid.prefix(8)) + "…" }
        return ""
    }

    private func runtime(_ item: CleanItem, _ details: [String: String]) -> String? {
        if let r = item.simulator?.runtime { return r }
        guard let first = details[item.id]?.components(separatedBy: " · ").first else { return nil }
        return ["iOS ", "watchOS ", "tvOS ", "visionOS "].contains(where: first.hasPrefix) ? first : nil
    }

    /// App names from "đã cài X" / "installed X" in the detail line.
    private func installedApps(_ items: [CleanItem], details: [String: String]) -> [String] {
        var out: [String] = []
        for it in items {
            for part in (details[it.id] ?? it.reason).components(separatedBy: " · ") {
                for prefix in ["đã cài ", "installed "] where part.hasPrefix(prefix) {
                    let app = String(part.dropFirst(prefix.count))
                    if !out.contains(app) { out.append(app) }
                }
            }
        }
        return out
    }
}

// MARK: - Screen 14: sensitive agent data

struct AgentConfirmView: View {
    @Binding var model: ConfirmModel
    let home: String
    let scans: [Category: CategoryScan]
    var onCancel: () -> Void
    var onConfirm: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        let items = model.items
        let n = items.count
        let details = scans[.agentData]?.details ?? [:]
        let title = n == 1 ? L("Move \(items[0].title) to the Trash?")
                           : L("Move \(n) folders to the Trash?")
        SheetChrome(width: 580) {
            SheetHeader(icon: Icons.warning, iconColor: p.review, title: title,
                        subtitle: L("You can restore from the Trash until you empty it."))
            VStack(spacing: 0) {
                ForEach(Array(items.prefix(5).enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Rule(color: p.line) }
                    HStack(spacing: 12) {
                        Image(systemName: Icons.folder).font(.system(size: 14)).foregroundColor(p.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(Typo.bodySemibold).foregroundColor(p.text).lineLimit(1)
                            Text([details[item.id] ?? item.reason, L("last used \(Fmt.relative(item.lastUsed).lowercased())")].joined(separator: " · "))
                                .font(Typo.small).foregroundColor(p.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(Fmt.bytes(item.bytes)).font(Typo.body).monospacedDigit().foregroundColor(p.text)
                    }
                    .padding(.vertical, 10)
                }
                if n > 5 {
                    Text(L("+\(n - 5) more")).font(Typo.small).foregroundColor(p.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                }
            }
            .padding(.horizontal, 14)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))

            VStack(alignment: .leading, spacing: 6) {
                Text(n == 1 ? L("This folder may contain") : L("These folders may contain"))
                    .font(Typo.sans(12, .bold)).foregroundColor(p.review)
                BulletList(items: [
                    L("Cookies and sign-in sessions for sites the agent used"),
                    L("Saved passwords and browser form data"),
                    L("History, settings and models of the agent"),
                ], dot: p.review)
                Text(L("The agent will have to sign in again next time. Folders you did not select are not touched."))
                    .font(Typo.small).foregroundColor(p.review).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.warnBannerBg))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.accentBorder, lineWidth: 1))

            AckRow(text: model.ackText(.agentRelogin), tint: .review,
                   isOn: Binding(get: { model.isOn(.agentRelogin) }, set: { model.set(.agentRelogin, $0) }))
            ConfirmButtons(model: model, style: .primary, onCancel: onCancel, onConfirm: onConfirm)
        }
    }
}
