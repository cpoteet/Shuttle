import Observation
import SwiftUI

// See docs/notes/implementation-notes.md#rows-out-of-reach
/// Which rows the pointer can be over, in groups, so a scroll changes a few rows now and then and never the thread.
@MainActor final class RowReach {
    @Observable final class Group {
        fileprivate(set) var isNear = true
        @ObservationIgnored fileprivate var top: CGFloat?
    }

    static let groupSize = 12

    private var groups: [Group] = []
    private var metrics: ScrollMetrics?

    func group(ofRow index: Int) -> Group {
        let number = index / Self.groupSize
        return groups.indices.contains(number) ? groups[number] : Group()
    }

    /// Before the rows ask for their groups. One left over would say where the last row ends, and wrongly.
    func show(rows count: Int) {
        let wanted = (count + Self.groupSize - 1) / Self.groupSize
        if groups.count > wanted { groups.removeLast(groups.count - wanted) }
        while groups.count < wanted { groups.append(Group()) }
    }

    /// Without a scroll too, as when a long row above it closes.
    func starts(_ group: Group, at top: CGFloat) {
        group.top = top
        update()
    }

    func moved(to metrics: ScrollMetrics) {
        self.metrics = metrics
        update()
    }

    /// Near is up to a window's height out of view, so a row is there before the pointer can be.
    private func update() {
        guard let metrics else { return }
        let margin = metrics.containerHeight
        let near = (metrics.offset - margin)...(metrics.offset + metrics.containerHeight + margin)
        for (number, group) in groups.enumerated() {
            let bottom = number + 1 < groups.count ? groups[number + 1].top : nil
            let isNear = group.top.map { $0 <= near.upperBound } ?? true && bottom.map { $0 >= near.lowerBound } ?? true
            if group.isNear != isNear { group.isNear = isNear }
        }
    }

    /// Another thread's rows are elsewhere.
    func reset() {
        metrics = nil
        for group in groups {
            group.top = nil
            if !group.isNear { group.isNear = true }
        }
    }
}

struct Reachable: ViewModifier {
    let reach: RowReach
    let group: RowReach.Group
    let startsGroup: Bool
    /// A lazy thread doesn't say where its rows are, also right after it was a whole one.
    let isLazy: Bool

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(isLazy || group.isNear)
            .background {
                if startsGroup {
                    Color.clear.onGeometryChange(for: CGFloat.self) { $0.frame(in: .thread).minY } action: {
                        reach.starts(group, at: $0)
                    }
                }
            }
    }
}
