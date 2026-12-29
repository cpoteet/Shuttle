import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor @Suite struct RowReachTests {
    private static let size = RowReach.groupSize

    /// Groups of 1,000 pt in a window of 500.
    private static func reach(groups: Int) -> RowReach {
        let reach = RowReach()
        reach.show(rows: groups * size)
        for number in 0..<groups { start(number, at: CGFloat(number) * 1_000, in: reach) }
        return reach
    }

    private static func start(_ number: Int, at top: CGFloat, in reach: RowReach) {
        reach.starts(reach.group(ofRow: number * size), at: top)
    }

    private static func metrics(at offset: CGFloat, of height: CGFloat = 10_000) -> ScrollMetrics {
        ScrollMetrics(contentHeight: height, containerHeight: 500, offset: offset,
                      distanceFromBottom: height - offset - 500)
    }

    private static func near(_ reach: RowReach, groups: Int) -> [Int] {
        (0..<groups).filter { reach.group(ofRow: $0 * size).isNear }
    }

    @Test func onlyRowsAroundTheWindowAreInReach() {
        let reach = Self.reach(groups: 10)
        #expect(Self.near(reach, groups: 10).count == 10)
        reach.moved(to: Self.metrics(at: 5_200))
        #expect(Self.near(reach, groups: 10) == [4, 5, 6])
        reach.moved(to: Self.metrics(at: 0))
        #expect(Self.near(reach, groups: 10) == [0, 1])
        reach.moved(to: Self.metrics(at: 9_500))
        #expect(Self.near(reach, groups: 10) == [8, 9])
    }

    @Test func rowsWithoutAPlaceAreInReach() {
        let reach = RowReach()
        reach.show(rows: 3 * Self.size)
        reach.moved(to: Self.metrics(at: 5_000))
        #expect(Self.near(reach, groups: 3) == [0, 1, 2])
    }

    /// Going back to an earlier message, or another density, leaves fewer and taller rows.
    @Test func theLastRowsOfAShorterThreadAreInReach() {
        let reach = Self.reach(groups: 10)
        reach.show(rows: 2 * Self.size)
        Self.start(1, at: 4_000, in: reach)
        reach.moved(to: Self.metrics(at: 7_500, of: 8_000))
        #expect(Self.near(reach, groups: 2) == [1])
    }

    @Test func anotherThreadStartsWithEveryRowInReach() {
        let reach = Self.reach(groups: 10)
        reach.moved(to: Self.metrics(at: 0))
        reach.reset()
        #expect(Self.near(reach, groups: 10).count == 10)
    }

    @Test func rowsThatMoveUpWithoutAScrollAreInReach() {
        let reach = Self.reach(groups: 4)
        reach.moved(to: Self.metrics(at: 0, of: 4_000))
        #expect(Self.near(reach, groups: 4) == [0, 1])
        // A long row of the first group closes.
        for (number, top) in [(1, 100), (2, 200), (3, 300)] { Self.start(number, at: CGFloat(top), in: reach) }
        #expect(Self.near(reach, groups: 4) == [0, 1, 2, 3])
    }
}
