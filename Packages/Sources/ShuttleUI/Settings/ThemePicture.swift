import SwiftUI

/// A small Shuttle window in a theme's own colors, whatever the look around it.
struct ThemePicture: View {
    private let theme: AppTheme

    init(_ theme: AppTheme) { self.theme = theme }

    var body: some View {
        ZStack {
            switch theme {
            case .light: SmallWindow().environment(\.colorScheme, .light)
            case .dark: SmallWindow().environment(\.colorScheme, .dark)
            case .system:
                SmallWindow().environment(\.colorScheme, .light)
                SmallWindow().clipShape(Seam(isClosed: true)).environment(\.colorScheme, .dark)
                ForEach(0..<5) { index in
                    Seam(shift: CGFloat(index - 2) * 1.8)
                        .stroke(ActivityPalette.thread(index), lineWidth: 1.9)
                }
                .environment(\.colorScheme, .light)
            }
        }
        .aspectRatio(Drawing.size, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private nonisolated enum Drawing {
    static let size = CGSize(width: 170, height: 108)
}

private struct SmallWindow: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / Drawing.size.width, y: size.height / Drawing.size.height)
            func fill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ corner: CGFloat,
                      _ color: Color) {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                                  cornerSize: CGSize(width: corner, height: corner)), with: .color(color))
            }
            fill(0, 0, 170, 108, 0, ActivityPalette.desk)
            context.clip(to: Path(roundedRect: CGRect(x: 13, y: 13, width: 144, height: 120),
                                  cornerSize: CGSize(width: 7, height: 7)))
            fill(13, 13, 144, 95, 0, ActivityPalette.window)
            fill(13, 13, 39, 95, 0, ActivityPalette.panel)
            fill(51.5, 13, 1, 95, 0, ActivityPalette.hairline)
            for (index, color) in [Color.red, .yellow, .green].enumerated() {
                fill(18.2 + CGFloat(index) * 5.5, 18.2, 3.6, 3.6, 1.8, color)
            }
            fill(16, 39, 33, 10, 3.5, ActivityPalette.selected)
            for (row, (thread, width)) in [(0, 18), (2, 16), (3, 19), (1, 13)].enumerated() {
                let y = 32 + CGFloat(row) * 12
                fill(19, y - 2, 4, 4, 2, ActivityPalette.thread(thread))
                fill(26, y - 1.3, CGFloat(width), 2.6, 1.3, ActivityPalette.muted.opacity(0.55))
            }
            fill(104, 24, 44, 12, 6, ActivityPalette.bubble)
            for (y, width) in [(46, 66), (53, 78), (60, 48)] {
                fill(62, CGFloat(y), CGFloat(width), 3, 1.5, ActivityPalette.text.opacity(0.5))
            }
            fill(60, 85, 89, 15, 7.5, ActivityPalette.outline)
            fill(61, 86, 87, 13, 6.5, ActivityPalette.card)
            fill(136.5, 88, 9, 9, 4.5, ActivityPalette.accent)
        }
    }
}

/// Where the light half meets the dark one: a bend of the icon's threads.
private struct Seam: Shape {
    var shift: CGFloat = 0
    var isClosed = false

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 104, y: -2))
        path.addCurve(to: CGPoint(x: 66, y: 60), control1: CGPoint(x: 104, y: 34), control2: CGPoint(x: 66, y: 40))
        path.addCurve(to: CGPoint(x: 82, y: 110), control1: CGPoint(x: 66, y: 80), control2: CGPoint(x: 94, y: 84))
        if isClosed {
            path.addLine(to: CGPoint(x: 180, y: 110))
            path.addLine(to: CGPoint(x: 180, y: -2))
            path.closeSubpath()
        }
        return path.applying(CGAffineTransform(scaleX: rect.width / Drawing.size.width,
                                               y: rect.height / Drawing.size.height).translatedBy(x: shift, y: 0))
    }
}
