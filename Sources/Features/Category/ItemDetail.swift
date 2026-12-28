import SwiftUI
import AppKit

/// What the detail panel under a row says about one item. Pure, so it is unit-tested.
struct ItemDetail: Equatable {
    struct Fact: Equatable {
        var label: String
        var value: String
        var mono = false
    }

    var facts: [Fact]
    /// What cleaning this item does, in one sentence; nil wording explains why it is never cleaned.
    var consequence: String
    /// True when the consequence cannot be undone (drawn in the danger colour).
    var irreversible: Bool

    static func make(_ item: CleanItem, detail: String?, home: String) -> ItemDetail {
        var facts: [Fact] = []
        facts.append(Fact(label: L("Location"), value: Fmt.abbreviate(item.path, home: home), mono: true))
        if let repo = item.repoPath {
            facts.append(Fact(label: L("Repo"), value: Fmt.abbreviate(repo, home: home), mono: true))
        }
        facts.append(Fact(label: L("Size"), value: Fmt.bytes(item.bytes)))
        if item.category == .simulators {
            if let r = item.simulator?.runtime { facts.append(Fact(label: L("Runtime"), value: r)) }
            if UUID(uuidString: item.id) != nil { facts.append(Fact(label: L("UDID"), value: item.id, mono: true)) }
        }
        if let f = item.file {
            // The user's files (DESIGN §8): when it was taken, what the installer holds, what is installed.
            if let c = f.captured { facts.append(Fact(label: L("Taken"), value: "\(Fmt.relative(c)) · \(Fmt.dayTime(c))")) }
            if let name = f.appName {
                facts.append(Fact(label: L("In the installer"),
                                  value: [name, f.appVersion, f.appBundleID].compactMap { $0 }.joined(separator: " · ")))
            }
            if let path = f.installedPath {
                facts.append(Fact(label: L("Installed"),
                                  value: Fmt.abbreviate(path, home: home) + (f.installedVersion.map { " · \($0)" } ?? ""), mono: true))
            }
            facts.append(Fact(label: L("Last opened"), value: f.lastOpened.map { "\(Fmt.relative($0)) · \(Fmt.dayTime($0))" }
                                ?? (f.kind == .screenshot || f.kind == .recording ? L("Not opened since it was taken") : L("Never opened"))))
        } else {
            facts.append(Fact(label: L("Last used"), value: item.lastUsed.map { "\(Fmt.relative($0)) · \(Fmt.dayTime($0))" } ?? "—"))
        }
        facts.append(Fact(label: L("Why"), value: item.reason))
        if let d = detail, !d.isEmpty, d != item.reason {
            facts.append(Fact(label: L("Details"), value: d))
        }
        if !item.ownerBundleIDs.isEmpty {
            let apps = item.ownerBundleIDs.map(appName).joined(separator: ", ")
            facts.append(Fact(label: L("Owner app"),
                              value: L("\(apps) — skipped while it is running")))
        }
        if let a = item.action {
            let extra = a.paths.filter { $0 != item.path && $0 != item.repoPath }
            if !extra.isEmpty {
                facts.append(Fact(label: L("Also touches"),
                                  value: (extra.prefix(5).map { Fmt.abbreviate($0, home: home) }
                                            + (extra.count > 5 ? [L("+\(extra.count - 5) more")] : [])).joined(separator: "\n"), mono: true))
            }
        }

        let (text, irreversible) = consequence(item)
        return ItemDetail(facts: facts, consequence: text, irreversible: irreversible)
    }

    static func consequence(_ item: CleanItem) -> (String, Bool) {
        // A kept simulator is never deleted, but "Erase data…" can still empty it (SPEC §5.2).
        if item.canErase, !item.safety.isSelectable {
            return (L("Never deleted. Erase data empties it: its apps and their data go for good, the device stays."), false)
        }
        guard item.safety.isSelectable, let action = item.action else {
            return (L("Never cleaned: Agent Sweeper only lists it so you can see where the space goes."), false)
        }
        switch action {
        case .trash:
            return (L("Moved to the Trash. You can put it back from there."), false)
        case .delete where item.id == XcodeExportFiles.itemID:
            return (L("Deleted outright, not moved to the Trash. Xcode makes new working copies at the next export."), true)
        case .delete:
            return (L("Deleted outright. It is a cache that is rebuilt when needed."), false)
        case .gitWorktreeRemove(_, _, let branch):
            let b = branch.map { L(", then git branch -d \($0) (only if merged)") } ?? ""
            return (L("git worktree remove (never --force)\(b)."), false)
        case .gitWorktreePrune:
            return (L("git worktree prune: drops the record of a folder that no longer exists."), false)
        case .simctlDelete(let udid):
            return (L("xcrun simctl delete \(udid). The simulator and everything installed in it are gone for good."), true)
        case .simctlShutdown(let udid):
            return (L("xcrun simctl shutdown \(udid). Nothing is deleted; it can be booted again."), false)
        case .simctlErase(let udid):
            return (L("xcrun simctl erase \(udid). Its apps and their data are gone for good; the device stays."), true)
        case .processTerminate, .processKill:
            return (L("Stops the process. Nothing on disk is deleted; the agent or tool can start it again."), false)
        case .dockerStop:
            return (L("docker stop. Volumes and data are kept; start the stack again to undo."), false)
        }
    }

    private static func appName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}

/// The panel drawn under an opened row.
struct ItemDetailPanel: View {
    @Environment(\.palette) private var p
    let item: CleanItem
    let detail: ItemDetail
    let selected: Bool
    var onToggleSelect: () -> Void
    var onReveal: () -> Void
    var onCopyPath: () -> Void
    /// Size history and profile from the ledger (SPEC §9.2); empty when growth watching has none.
    var growth: (points: [SizePoint], profile: ItemProfile?) = ([], nil)
    var onRevealFile: (String) -> Void = { _ in }
    /// Simulators that can be erased (`CleanItem.canErase`): opens the "Erase data?" sheet.
    var onErase: (() -> Void)? = nil
    var eraseDisabled = false

    var body: some View {
        // Screenshots show a QuickLook thumbnail left of the facts (screen 20).
        if item.category == .screenshots {
            HStack(alignment: .top, spacing: 16) {
                QuickLookThumbnail(path: item.path)
                content
            }
            .modifier(DetailPadding())
        } else {
            content.modifier(DetailPadding())
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 11) {
                ForEach(Array(detail.facts.enumerated()), id: \.offset) { _, f in
                    GridRow {
                        Text(f.label).monoLabel().foregroundColor(p.muted)
                            .gridColumnAlignment(.leading)
                        Text(f.value)
                            .font(f.mono ? Typo.mono(11.5) : Typo.small)
                            .foregroundColor(p.body)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            GrowthDetailSection(points: growth.points, profile: growth.profile, onReveal: onRevealFile)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: detail.irreversible ? "exclamationmark.triangle" : (item.isSelectable ? "info.circle" : "lock"))
                    .font(.system(size: 11))
                Text(detail.consequence).font(Typo.small).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(detail.irreversible ? p.danger : (item.isSelectable ? p.secondary : p.keep))

            HStack(spacing: 8) {
                if item.isSelectable {
                    Button(selected ? L("Deselect") : L("Select"), action: onToggleSelect)
                        .buttonStyle(.sweep(selected ? .secondary : .primary))
                }
                Button(L("Show in Finder"), action: onReveal)
                    .buttonStyle(.sweep(.secondary))
                if let onErase {
                    Button(L("Erase data…"), action: onErase)
                        .buttonStyle(.sweep(.secondary))
                        .disabled(eraseDisabled)
                        .help(L("Deletes the apps and data inside this simulator and keeps the device"))
                }
                Button(L("Copy path"), action: onCopyPath)
                    .buttonStyle(.sweep(.ghost))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DetailPadding: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.leading, ColumnsLayout.rowLeading)
            .padding(.trailing, 24)
            .padding(.top, 14)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
