import SwiftUI

/// Its content's own height up to `limit`, whatever it is offered.
public struct FittedHeight: Layout {
    private let limit: CGFloat

    public init(limit: CGFloat) { self.limit = limit }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: min(sizes.map(\.height).max() ?? 0, limit))
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

public nonisolated enum WindowFit {
    /// `frame` moved up when its bottom is below `screen`, but not past the top.
    public static func frame(_ frame: CGRect, in screen: CGRect) -> CGRect {
        guard frame.minY < screen.minY else { return frame }
        var fitted = frame
        fitted.origin.y = min(screen.minY, screen.maxY - frame.height)
        return fitted
    }
}
