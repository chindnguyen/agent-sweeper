import SwiftUI
import AppKit
import QuickLookThumbnailing

// MARK: - Grouping (DESIGN §8)

enum UserFileGrouping {
    /// Group of each item: installers by app ("Figma", "Not installed", "Installer packages (.pkg)",
    /// "In use"), screenshots by the month they were taken.
    static func hints(_ items: [CleanItem], home: String) -> [String: FolderHint] {
        var out: [String: FolderHint] = [:]
        guard let category = items.first?.category else { return out }
        if category == .screenshots {
            var folders: [String: [String]] = [:]
            for i in items {
                let k = monthKey(i)
                let f = Fmt.abbreviate(i.file?.folder ?? (i.path as NSString).deletingLastPathComponent, home: home)
                if !(folders[k] ?? []).contains(f) { folders[k, default: []].append(f) }
            }
            for i in items {
                let k = monthKey(i)
                out[i.id] = FolderHint(id: "month:" + k, title: monthTitle(i.file?.captured ?? i.lastUsed),
                                       subtitle: (folders[k] ?? []).joined(separator: " · "))
            }
            return out
        }
        for i in items { out[i.id] = installerHint(i, home: home) }
        return out
    }

    static func installerHint(_ i: CleanItem, home: String) -> FolderHint {
        if i.safety == .keep {
            return FolderHint(id: "inst:inuse", title: L("In use"), subtitle: L("Mounted, just downloaded, tagged or still downloading"))
        }
        guard let f = i.file else { return FolderHint(id: "inst:other", title: L("Other disk images"), subtitle: nil) }
        if f.kind == .package {
            return FolderHint(id: "inst:pkg", title: L("Installer packages (.pkg)"),
                              subtitle: L("The app inside a package can't be read, so packages always need review"))
        }
        guard let name = f.appName else {
            return FolderHint(id: "inst:other", title: L("Other disk images"), subtitle: L("No app could be read from these disk images"))
        }
        guard let path = f.installedPath, let v = f.installedVersion else {
            return FolderHint(id: "inst:notinstalled", title: L("Not installed"),
                              subtitle: L("The app inside is not in /Applications or ~/Applications"))
        }
        return FolderHint(id: "inst:app:" + (f.appBundleID ?? name), title: name,
                          subtitle: Fmt.abbreviate(path, home: home) + " · " + L("installed \(v)"))
    }

    static func monthKey(_ i: CleanItem) -> String {
        guard let d = i.file?.captured ?? i.lastUsed else { return "unknown" }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// "November 2026" / "Tháng 11 2026".
    static func monthTitle(_ date: Date?) -> String {
        guard let date else { return L("Unknown date") }
        let f = DateFormatter()
        f.locale = L10n.locale()
        f.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        let s = f.string(from: date)
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

// MARK: - Copy

enum UserFileCopy {
    /// Page title of the off state and the switch in Settings.
    static func offTitle(_ c: Category) -> String {
        c == .installers ? L("Clean up installers you're done with") : L("Clean up old screenshots")
    }

    static func offBody(_ c: Category, options: UserFileOptions) -> String {
        if c == .installers {
            return L("Finds .dmg and .pkg files directly in ~/Downloads. An installer whose app is already installed at the same or a newer version, and that hasn't been opened for \(options.installerStaleDays) days, is safe. Everything only goes to the Trash and is never cleaned automatically.")
        }
        return L("Finds screenshots and screen recordings directly on the Desktop and in the folder macOS saves them to. Those older than \(options.screenshotMinAgeDays) days that you never opened again are safe. Everything only goes to the Trash, and automatically only if you turn that on in Settings.")
    }

    static func offPrivacy(_ c: Category) -> String {
        c == .installers
            ? L("macOS will ask to let Agent Sweeper read your Downloads folder when you turn this on. The app only reads names, sizes, dates and, for .dmg files, the version of the app inside; the disk image is attached read-only and detached right away.")
            : L("macOS will ask to let Agent Sweeper read your Desktop when you turn this on. The app only reads names, sizes, dates and whether a file was opened again.")
    }

    static func offSubtitle(_ c: Category) -> String {
        c == .installers ? L("Off · ~/Downloads is not read") : L("Off · the Desktop is not read")
    }

    static func turnOn(_ c: Category) -> String {
        c == .installers ? L("Turn on and scan installers") : L("Turn on and scan screenshots")
    }

    /// Screenshots in a folder synced by iCloud, among `items`.
    static func cloudSynced(_ items: [CleanItem]) -> Int { items.filter { $0.file?.cloudSynced == true }.count }
}

// MARK: - Off state (screen 21)

struct UserFilesOffView: View {
    @ObservedObject var store: SweeperStore
    let category: Category
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: CategoryCopy.title(category), subtitle: UserFileCopy.offSubtitle(category), progress: nil) {
                EmptyView()
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: Icons.category(category)).font(.system(size: 18)).foregroundColor(p.accent)
                    Text(UserFileCopy.offTitle(category)).font(Typo.sans(15, .semibold)).foregroundColor(p.text)
                    Spacer()
                    Text(L("OFF")).monoLabel().foregroundColor(p.keep)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(p.keepBg))
                }
                Text(UserFileCopy.offBody(category, options: AppSettings().userFileOptions))
                    .font(Typo.body).foregroundColor(p.body).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: Icons.lock).font(.system(size: 12)).foregroundColor(p.accent).padding(.top, 1)
                    Text(UserFileCopy.offPrivacy(category)).font(Typo.small).foregroundColor(p.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 3).fill(p.panel))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.border, lineWidth: 1))
                HStack(spacing: 8) {
                    Spacer()
                    Button(L("Open Settings")) { store.openSettings(.files) }
                        .buttonStyle(.sweep(.secondary))
                    Button(UserFileCopy.turnOn(category)) { store.enable(category) }
                        .buttonStyle(.sweep(.primary))
                }
            }
            .padding(24)
            .frame(width: 520)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - QuickLook thumbnail (screen 20)

/// A QuickLook thumbnail of a file (read-only). Shows a placeholder until it arrives.
struct QuickLookThumbnail: View {
    let path: String
    var size = CGSize(width: 176, height: 110)
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill(p.line)
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Text("QuickLook").font(Typo.mono(11)).foregroundColor(p.muted)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.control, lineWidth: 1))
        .accessibilityLabel(L("Preview"))
        .task(id: path) {
            guard !isSnapshot else { return }
            image = await Self.thumbnail(path, size: size)
        }
    }

    static func thumbnail(_ path: String, size: CGSize) async -> NSImage? {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: size, scale: scale,
                                               representationTypes: .thumbnail)
        return await withCheckedContinuation { cont in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                cont.resume(returning: rep?.nsImage)
            }
        }
    }
}
