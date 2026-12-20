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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            bar
            chips
            actions
            footer
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .background(RoundedRectangle(cornerRadius: 4).fill(p.surface))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.accentBorder, lineWidth: 1))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 20))
                .foregroundColor(p.safe)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(L("Just cleaned \(summary.done) items · \(summary.skipped) skipped · \(summary.failed) errors"))
                        .font(Typo.small).foregroundColor(p.secondary)
                    if summary.dryRun {
                        Text(L("Dry run")).monoLabel().foregroundColor(p.review)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(p.reviewBg))
                    }
                }
                Text(L("Reclaimed \(Fmt.bytes(summary.bytes))"))
                    .font(Typo.sans(30, .bold)).tracking(-0.5).monospacedDigit().foregroundColor(p.text)
                freeLine
            }
            Spacer(minLength: 8)
            Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain)
                .pointer()
                .foregroundColor(p.secondary)
                .accessibilityLabel(L("Close"))
        }
    }

    @ViewBuilder private var freeLine: some View {
        if let before = summary.freeBefore, let after = summary.freeAfter, let name = summary.volume {
            (Text(L("from data AI coding agents left behind · free on \(name):") + " ") + Text(Fmt.diskBytes(before))
             + Text(" → ") + Text(Fmt.diskBytes(after)).foregroundColor(p.safe).bold())
                .font(Typo.body).foregroundColor(p.body).monospacedDigit().lineLimit(1)
        } else {
            Text(L("from data AI coding agents left behind"))
                .font(Typo.body).foregroundColor(p.body)
        }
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
            .background(p.border)
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
        .frame(height: 8)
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

    private var actions: some View {
        VStack(spacing: 14) {
            Rule(color: p.line)
            HStack(spacing: 8) {
                Text(L("Show your teammates?")).font(Typo.body).foregroundColor(p.body)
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

    private var footer: some View {
        HStack(spacing: 0) {
            (Text(L("Total since you started:") + " ") + Text(Fmt.bytes(summary.lifetimeBytes)).foregroundColor(p.text).bold()
             + Text(" " + L("over \(summary.lifetimeRuns) cleanups")) + Text(" · "))
                .font(Typo.sans(11.5)).foregroundColor(p.secondary)
            Button(L("Don't suggest sharing again"), action: onDisable)
                .buttonStyle(.plain)
                .font(Typo.sans(11.5))
                .foregroundColor(p.accent)
                .pointer()
        }
        .lineLimit(1)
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
