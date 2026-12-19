import SwiftUI

// Scan-in-progress indicators. Drawn shapes (not ProgressView) so they render in snapshots.

/// A small rotating arc over a faint track.
struct Spinner: View {
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    var size: CGFloat = 12
    var color: Color?
    @State private var spinning = false

    var body: some View {
        let line = max(1.5, size / 7)
        ZStack {
            // Track follows the arc colour when one is given (e.g. on the accent-filled sidebar row).
            Circle().stroke(color.map { $0.opacity(0.25) } ?? p.line, lineWidth: line)
            Circle()
                .trim(from: 0, to: 0.3)
                .stroke(color ?? p.accent, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(isSnapshot ? nil : .linear(duration: 0.8).repeatForever(autoreverses: false), value: spinning)
        }
        .frame(width: size, height: size)
        .onAppear { if !isSnapshot { spinning = true } }
        .accessibilityElement()
        .accessibilityLabel(L("Scanning"))
    }
}

/// A 3pt bar along the bottom of the page header: filled to the share of categories finished,
/// with a highlight sweeping across the filled part so it reads as alive between steps.
struct ScanProgressBar: View {
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot
    var fraction: Double
    @State private var sweep = false

    var body: some View {
        GeometryReader { g in
            let filled = g.size.width * CGFloat(min(1, max(0.08, fraction)))
            ZStack(alignment: .leading) {
                Rectangle().fill(p.line)
                Rectangle().fill(p.accentFill).frame(width: filled)
                    .animation(.easeOut(duration: 0.3), value: fraction)
                LinearGradient(colors: [p.accentFill.opacity(0), p.accentHover, p.accentFill.opacity(0)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 120)
                    .offset(x: sweep ? filled : -120)
                    .animation(isSnapshot ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false), value: sweep)
                    .frame(width: filled, alignment: .leading)
                    .clipped()
            }
        }
        .frame(height: 3)
        .onAppear { if !isSnapshot { sweep = true } }
        .accessibilityElement()
        .accessibilityLabel(L("Scan progress"))
        .accessibilityValue("\(Int((fraction * 100).rounded()))%")
    }
}
