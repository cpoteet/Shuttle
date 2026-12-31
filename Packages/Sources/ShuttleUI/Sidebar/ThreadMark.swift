import AppKit
import ShuttleCore
import SwiftUI

/// A folder's color as a small S, like the icon's threads.
struct ThreadMark: View {
    let thread: FolderThread

    var body: some View {
        Self.curve
            .stroke(ActivityPalette.thread(thread.paletteIndex),
                    style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: SidebarMetrics.icon, height: SidebarMetrics.icon)
            .accessibilityHidden(true)
    }

    private static let lineWidth: CGFloat = 2.4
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

extension ThreadMark {
    /// For a menu, which draws images only.
    static func image(_ thread: FolderThread) -> NSImage { images[thread]! }

    private static let images = Dictionary(uniqueKeysWithValues: FolderThread.allCases.map { ($0, drawn($0)) })

    private static func drawn(_ thread: FolderThread) -> NSImage {
        let color = NSColor(ActivityPalette.thread(thread.paletteIndex))
        let image = NSImage(size: CGSize(width: SidebarMetrics.icon, height: SidebarMetrics.icon), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(curve.cgPath)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
            return true
        }
        // Drawn anew each time, as its color differs in dark.
        image.cacheMode = .never
        return image
    }
}

extension FolderThread {
    func colorName(isDark: Bool) -> LocalizedStringKey {
        switch self {
        case .red: "Red"
        case .orange: "Orange"
        case .gold: "Gold"
        case .teal: "Teal"
        case .navy: isDark ? "Cream" : "Navy"
        }
    }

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
