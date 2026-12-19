import SwiftUI

/// The app mark (logo option A, "prompt sweep"): an agent's `›_` prompt whose cursor breaks into
/// pixels drifting off to the top right. Drawn as vectors on the icon's 1024 grid (see
/// `docs/brand/app-icon.svg`) so it stays crisp at sidebar size and follows the theme colors.
struct LogoMark: View {
    @Environment(\.palette) private var p
    var size: CGFloat = 22

    var body: some View {
        Canvas { ctx, canvas in
            let k = canvas.width / 1024
            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * k, y: y * k, width: w * k, height: h * k)
            }
            // Tile: squircle 824 at (100, 100), corner 185.
            let tile = Path(roundedRect: r(100, 100, 824, 824), cornerRadius: 185 * k, style: .continuous)
            ctx.fill(tile, with: .color(p.bg))
            ctx.stroke(tile, with: .color(p.control), lineWidth: max(1, 24 * k))

            var prompt = Path()
            prompt.move(to: CGPoint(x: 286 * k, y: 340 * k))
            prompt.addLine(to: CGPoint(x: 466 * k, y: 512 * k))
            prompt.addLine(to: CGPoint(x: 286 * k, y: 684 * k))
            ctx.stroke(prompt, with: .color(p.accent),
                       style: StrokeStyle(lineWidth: 72 * k, lineCap: .round, lineJoin: .round))

            let pixels: [(CGRect, CGFloat, Double)] = [
                (r(524, 648, 236, 72), 14, 1),      // cursor
                (r(606, 520, 52, 52), 8, 0.75),
                (r(692, 430, 40, 40), 7, 0.5),
                (r(756, 352, 28, 28), 5, 0.28),
            ]
            for (rect, corner, opacity) in pixels {
                ctx.fill(Path(roundedRect: rect, cornerRadius: corner * k), with: .color(p.accent.opacity(opacity)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
