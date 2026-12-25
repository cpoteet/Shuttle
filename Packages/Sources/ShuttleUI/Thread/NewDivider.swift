import ShuttleCore
import SwiftUI

/// Above the first thing another session brought in since the user last looked.
struct NewDivider: View {
    let thread: FolderThread

    var body: some View {
        HStack(spacing: 10) {
            wave
            Text("New")
                .font(.system(size: TypeSize.detail, weight: .semibold))
                .foregroundStyle(ShuttleTheme.text)
                .accessibilityAddTraits(.isHeader)
            wave
        }
        .frame(maxWidth: .infinity)
    }

    private var wave: some View {
        WavyLine()
            .stroke(ActivityPalette.thread(thread.paletteIndex),
                    style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            .frame(height: WavyLine.amplitude * 2 + 2)
            .accessibilityHidden(true)
    }
}

/// Whole waves only, so both ends of a line lie at its middle height.
nonisolated struct WavyLine: Shape {
    static let amplitude: CGFloat = 3
    private static let period: CGFloat = 18

    func path(in rect: CGRect) -> Path {
        let waves = max((rect.width / Self.period).rounded(), 1)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            for x in stride(from: CGFloat(1.5), to: rect.width, by: 1.5) {
                path.addLine(to: point(at: x, waves: waves, in: rect))
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }

    private func point(at x: CGFloat, waves: CGFloat, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + x, y: rect.midY - Self.amplitude * sin(x / rect.width * waves * 2 * .pi))
    }
}
