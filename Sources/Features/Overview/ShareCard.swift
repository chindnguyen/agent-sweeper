import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - "Reclaimed X GB" card (SPEC §9.3, artboard ShareCard.dc.html A)
//
// Shown at the top of the Overview in place of the result banner after a manual clean of 5 GB or
// more. Nothing leaves the Mac unless the user clicks Copy, Save Image… or Share… and then picks
// where it goes; the app holds no social account and never posts on its own.

struct ShareCard: View {
    @Environment(\.palette) private var p
    let summary: ShareSummary
    var onClose: () -> Void
    var onDisable: () -> Void

    @State private var anchor = ShareAnchor()
    @State private var copied = false
    @State private var hovering = false
    @Environment(\.isSnapshot) private var isSnapshot

    /// The card closes on its own this long after it is on screen; the wait starts over each time
    /// the mouse leaves it, and never runs out while the mouse is over it (SPEC §9.3).
    static let autoHideSeconds: UInt64 = 120

    var body: some View {
        // A result panel, not another overview card: tinted `infoBannerBg` with its border, a mono
        // status line on top, and the number in `safe`, so it never reads as part of the hero
        // below it (which is neutral `surface`, with the number in `text`).
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                bar
                chips
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 16)
            Rule(color: p.infoBannerBorder)
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(p.infoBannerBg))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.infoBannerBorder, lineWidth: 1))
        .onHover { hovering = $0 }
        // Runs only while the card is on screen (window open, on the Overview), and starts again when
        // the mouse leaves it.
        .task(id: hovering) {
            guard !hovering, !isSnapshot else { return }
            try? await Task.sleep(nanoseconds: Self.autoHideSeconds * 1_000_000_000)
            if !Task.isCancelled { onClose() }
        }
        .padding(.bottom, 8)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundColor(p.safe)
                Text(L("Cleanup done · \(Fmt.time(summary.date))")).monoLabel().foregroundColor(p.safe)
                if summary.dryRun { DryRunTag() }
                Spacer(minLength: 8)
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain)
                    .pointer()
                    .foregroundColor(p.secondary)
                    .accessibilityLabel(L("Close"))
            }
            (Text(L("Reclaimed") + " ") + Text(Fmt.bytes(summary.bytes)).foregroundColor(p.safe))
                .font(Typo.sans(30, .bold)).tracking(-0.5).monospacedDigit().foregroundColor(p.text)
            metaLine
        }
    }

    private var metaLine: some View {
        var line = Text(L("\(summary.done) cleaned · \(summary.skipped) skipped · \(summary.failed) errors"))
        if let before = summary.freeBefore, let after = summary.freeAfter, let name = summary.volume {
            line = line + Text(" · " + L("free on \(name):") + " ") + Text(Fmt.diskBytes(before))
                + Text(" → ") + Text(Fmt.diskBytes(after)).foregroundColor(p.safe).bold()
        }
        return line.font(Typo.body).foregroundColor(p.body).monospacedDigit().lineLimit(1)
    }

    /// Same segments as the hero's "Made of" bar: one per category, in its chart color.
    private var bar: some View {
        GeometryReader { geo in
            let parts = summary.parts
            let total = Double(max(1, parts.reduce(Int64(0)) { $0 + $1.bytes }))
            let room = geo.size.width - CGFloat(max(0, parts.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    Rectangle().fill(p.color(for: part.category))
                        .frame(width: max(3, room * CGFloat(Double(part.bytes) / total)))
                }
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var chips: some View {
        FlowRow(spacing: 6) {
            ForEach(Array(summary.parts.enumerated()), id: \.offset) { _, part in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(p.color(for: part.category)).frame(width: 7, height: 7)
                    Text("\(CategoryCopy.title(part.category)) \(Fmt.bytes(part.bytes))")
                        .font(Typo.mono(11)).foregroundColor(p.body).lineLimit(1)
                }
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3).fill(p.control))
            }
        }
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Show your teammates?")).font(Typo.bodySemibold).foregroundColor(p.text)
                HStack(spacing: 0) {
                    (Text(L("Total since you started:") + " ") + Text(Fmt.bytes(summary.lifetimeBytes)).foregroundColor(p.text).bold()
                     + Text(" " + (summary.lifetimeRuns == 1 ? L("on your first cleanup")
                                                            : L("over \(summary.lifetimeRuns) cleanups"))) + Text(" · "))
                        .font(Typo.sans(11.5)).foregroundColor(p.secondary)
                    Button(L("Don't suggest sharing again"), action: onDisable)
                        .buttonStyle(.plain)
                        .font(Typo.sans(11.5))
                        .foregroundColor(p.accent)
                        .pointer()
                }
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button(copied ? L("Copied") : L("Copy")) {
                ShareActions.copy(summary)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
            .buttonStyle(.sweep(.secondary))
            Button(L("Save Image…")) { ShareActions.saveImage(summary) }
                .buttonStyle(.sweep(.secondary))
            Button { ShareActions.share(summary, from: anchor.view) } label: {
                Label(L("Share…"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.sweep(.primary))
            .background(ShareAnchorView(anchor: anchor))
        }
    }
}

/// "DRY RUN" next to a status line (dev build: nothing was really removed).
struct DryRunTag: View {
    @Environment(\.palette) private var p
    var body: some View {
        Text(L("Dry run")).monoLabel().foregroundColor(p.review)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(p.reviewBg))
    }
}

// MARK: - Progress while a manual clean runs (artboard A0)

/// Takes the place of the result at the top of the Overview (and of a category page) from the
/// moment the confirmation closes; when the Executor returns it becomes the result banner, or the
/// "Reclaimed" card from 5 GB.
struct CleanProgressCard: View {
    @Environment(\.palette) private var p
    let progress: CleanProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Spinner(size: 11, color: p.accent)
                Text(L("Cleaning… · \(progress.finished) of \(progress.total)")).monoLabel().foregroundColor(p.accent)
                if progress.dryRun { DryRunTag() }
                Spacer(minLength: 8)
                Text(L("\(progress.done) cleaned · \(progress.skipped) skipped · \(progress.failed) errors"))
                    .font(Typo.small).foregroundColor(p.secondary).monospacedDigit().lineLimit(1)
            }
            (Text(L("Cleaned") + " ") + Text(Fmt.bytes(progress.bytes)).foregroundColor(p.text)
             + Text(" " + L("of \(Fmt.bytes(progress.totalBytes))")).foregroundColor(p.secondary))
                .font(Typo.sans(24, .bold)).monospacedDigit().foregroundColor(p.text)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(p.border)
                    Rectangle().fill(p.accentFill).frame(width: geo.size.width * CGFloat(progress.fraction))
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
            }
            .frame(height: 6)
            .accessibilityElement()
            .accessibilityLabel(L("Cleaning… · \(progress.finished) of \(progress.total)"))
            HStack(spacing: 6) {
                if let c = progress.currentCategory, let t = progress.currentTitle {
                    Text(L("Now:")).font(Typo.small).foregroundColor(p.secondary)
                    Text("\(CategoryCopy.title(c)) · \(t)").font(Typo.mono(11)).foregroundColor(p.body)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(L("Each item is checked again first; anything just used is skipped."))
                    .font(Typo.sans(11.5)).foregroundColor(p.muted).lineLimit(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 4).fill(p.accentBg))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.accentBorder, lineWidth: 1))
        .padding(.bottom, 8)
    }
}

/// Lays children left to right and wraps to the next line (the category chips).
struct FlowRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews) {
            var x = bounds.minX
            for i in row.indices {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? s.width : row.width + spacing + s.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? s.width : row.width + spacing + s.width
            row.height = max(row.height, s.height)
            row.indices.append(i)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - The share image (artboard B)

/// 1200 × 630 px (drawn at 600 × 315 pt, rendered at 2×). Always dark, so the image looks the same
/// wherever it is posted; text in the app's language.
struct ShareImageView: View {
    let summary: ShareSummary
    private let p = Palette.dark

    static let size = CGSize(width: 600, height: 315)

    var body: some View {
        ZStack(alignment: .topLeading) {
            p.bg
            Circle()
                .fill(RadialGradient(colors: [p.accentFill.opacity(0.22), p.accentFill.opacity(0)],
                                     center: .center, startRadius: 0, endRadius: 105))
                .frame(width: 300, height: 300)
                .offset(x: Self.size.width - 240, y: -80)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    BrandLockup(fontSize: 13, iconSize: 20)
                    Spacer()
                    if summary.dryRun {
                        Text(L("Dry run")).monoLabel().foregroundColor(p.review)
                    }
                }
                Text(L("I just reclaimed")).font(Typo.sans(15)).foregroundColor(p.body)
                    .padding(.top, 26)
                Text(ShareSummary.roundedGB(summary.bytes))
                    .font(Typo.sans(68, .bold)).tracking(-2).monospacedDigit().foregroundColor(p.text)
                    .lineLimit(1)
                Text(L("that my AI coding agents left behind")).font(Typo.sans(15)).foregroundColor(p.body)
                    .padding(.top, 6)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 7) {
                    imageBar.frame(width: 360, height: 6)
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        ForEach(Array(summary.top.enumerated()), id: \.offset) { _, part in
                            Text(ShareSummary.imageLabel(part.category, part.bytes))
                        }
                        Spacer(minLength: 8)
                        Text(ShareSummary.domain).foregroundColor(p.accent)
                    }
                    .font(Typo.mono(11)).foregroundColor(p.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 30)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .environment(\.palette, p)
        .environment(\.colorScheme, .dark)
    }

    /// Accent shades from the largest category down (the brand bar of the artboard).
    private var imageBar: some View {
        GeometryReader { geo in
            let parts = summary.top
            let total = Double(max(1, parts.reduce(Int64(0)) { $0 + $1.bytes }))
            let room = geo.size.width - CGFloat(max(0, parts.count - 1)) * 2
            let shades: [Double] = [1, 0.65, 0.4]
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    Rectangle().fill(p.accentFill.opacity(shades[min(i, shades.count - 1)]))
                        .frame(width: max(3, room * CGFloat(Double(part.bytes) / total)))
                }
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
    }

    /// The PNG, 1200 × 630.
    @MainActor static func png(_ summary: ShareSummary) -> Data? {
        let renderer = ImageRenderer(content: ShareImageView(summary: summary))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}

// MARK: - Copy / Save Image… / Share…

enum ShareActions {
    /// Copies the text with the link. Nothing else is put on the pasteboard.
    @MainActor static func copy(_ summary: ShareSummary) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(summary.shareText, forType: .string)
    }

    /// Saves the PNG where the user picks in the save panel.
    @MainActor static func saveImage(_ summary: ShareSummary) {
        guard let data = ShareImageView.png(summary) else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "agent-sweeper-reclaimed.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { NSSound.beep() }
    }

    /// The macOS share menu (Messages, Mail, AirDrop, X…) with the image and the text. The user
    /// picks a service and sends it from there; the app posts nothing itself.
    @MainActor static func share(_ summary: ShareSummary, from view: NSView?) {
        var items: [Any] = []
        if let data = ShareImageView.png(summary), let image = NSImage(data: data) { items.append(image) }
        items.append(summary.shareText)
        let picker = NSSharingServicePicker(items: items)
        guard let view = view ?? NSApp.keyWindow?.contentView else { return }
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }
}

/// The AppKit view under the Share… button, to anchor the share menu.
final class ShareAnchor {
    weak var view: NSView?
}

struct ShareAnchorView: NSViewRepresentable {
    let anchor: ShareAnchor
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        anchor.view = v
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}

// MARK: - Menu bar row (artboard E)

/// "Reclaimed 63 GB · share" under the menu's hero after a manual clean of 5 GB or more, until the
/// next scan; opens the window at the card.
struct ShareMenuLine: View {
    @Environment(\.palette) private var p
    let bytes: Int64
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up").font(.system(size: 11, weight: .semibold))
                (Text(L("Reclaimed \(ShareSummary.roundedGB(bytes))")).bold() + Text(" · " + L("share")))
                    .font(Typo.small).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundColor(p.secondary)
            }
            .foregroundColor(p.safe)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 3).fill(p.safeBg))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointer()
    }
}
