import ShuttleCore
import SwiftUI

/// A folder's color as a small S, like the icon's threads.
struct ThreadMark: View {
    let thread: FolderThread

    var body: some View {
        Self.curve
            .stroke(ActivityPalette.thread(thread.paletteIndex),
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            .frame(width: SidebarMetrics.icon, height: SidebarMetrics.icon)
            .accessibilityHidden(true)
    }

    private static let curve = Path { path in
        path.move(to: CGPoint(x: 1.5, y: 11.2))
        path.addLine(to: CGPoint(x: 8.2, y: 11.2))
        path.addArc(center: CGPoint(x: 8.2, y: 8.7), radius: 2.5, startAngle: .degrees(90), endAngle: .degrees(-90),
                    clockwise: true)
        path.addLine(to: CGPoint(x: 5.6, y: 6.2))
        path.addArc(center: CGPoint(x: 5.6, y: 4.3), radius: 1.9, startAngle: .degrees(90), endAngle: .degrees(270),
                    clockwise: false)
        path.addLine(to: CGPoint(x: 12.5, y: 2.4))
    }
}

extension FolderThread {
    /// In `ActivityPalette.thread(_:)`.
    var paletteIndex: Int {
        switch self {
        case .red: 0
        case .orange: 1
        case .gold: 2
        case .teal: 3
        case .navy: 4
        }
    }
}
