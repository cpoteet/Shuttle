import Foundation
import Testing
@testable import ShuttleUI

struct FolderOrderTests {
    private static let a = UUID(), b = UUID(), c = UUID()
    /// Open with three rows, closed, open with one.
    private static let blocks = [FolderOrder.Block(id: a, rows: 3), .init(id: b, rows: 0), .init(id: c, rows: 1)]

    private func landing(_ dragged: UUID, over: UUID, row: Int, y: CGFloat) -> FolderOrder.Landing? {
        FolderOrder.landing(of: dragged, over: over, row: row, y: y, in: Self.blocks)
    }

    @Test func aFolderLandsBetweenFoldersWhateverRowIsUnderThePointer() {
        let (a, b, c) = (Self.a, Self.b, Self.c)
        #expect(landing(c, over: a, row: 0, y: 10) == .before(a))
        #expect(landing(c, over: a, row: 1, y: 14) == .before(a))
        #expect(landing(c, over: a, row: 3, y: 14) == .before(b))
        #expect(landing(a, over: b, row: 0, y: 30) == .before(c))
        #expect(landing(a, over: c, row: 0, y: 4) == .before(c))
        #expect(landing(a, over: c, row: 1, y: 14) == .end)
        #expect(landing(b, over: c, row: 1, y: 27) == .end)
    }

    @Test func nothingLandsWhereItAlreadyIs() {
        let (a, b, c) = (Self.a, Self.b, Self.c)
        #expect(landing(a, over: a, row: 0, y: 5) == nil)
        #expect(landing(a, over: a, row: 3, y: 20) == nil)
        #expect(landing(b, over: a, row: 3, y: 20) == nil)
        #expect(landing(b, over: c, row: 0, y: 5) == nil)
        #expect(landing(c, over: c, row: 1, y: 20) == nil)
        #expect(landing(UUID(), over: a, row: 0, y: 5) == nil)
        #expect(landing(a, over: UUID(), row: 0, y: 5) == nil)
    }

    /// While the list scrolls under a still pointer, its place is told from the row it was over.
    @Test func aPlaceOutsideTheRowCounts() {
        let (a, b, c) = (Self.a, Self.b, Self.c)
        #expect(landing(a, over: a, row: 0, y: 500) == .end)
        #expect(landing(a, over: a, row: 1, y: 125) == .before(c))
        #expect(landing(c, over: b, row: 0, y: -100) == .before(a))
    }

    @Test func movingUpAndDownStopsAtTheEnds() {
        let (a, b, c) = (Self.a, Self.b, Self.c)
        let ids = [a, b, c]
        #expect(FolderOrder.up(a, in: ids) == nil)
        #expect(FolderOrder.up(b, in: ids) == .before(a))
        #expect(FolderOrder.up(c, in: ids) == .before(b))
        #expect(FolderOrder.down(a, in: ids) == .before(c))
        #expect(FolderOrder.down(b, in: ids) == .end)
        #expect(FolderOrder.down(c, in: ids) == nil)
        #expect(FolderOrder.down(UUID(), in: ids) == nil)
    }
}

@MainActor
struct FolderDragTests {
    @Test func onlyTheRowThatEndsTheListTakesItsEndBack() {
        let drag = FolderDrag()
        let old = FolderDrag.Row(folder: UUID(), index: 0), new = FolderDrag.Row(folder: UUID(), index: 0)
        #expect(drag.bottom == .infinity)
        drag.noteEnd(old, at: 500)
        drag.noteEnd(new, at: 547)
        drag.forgetEnd(old)
        #expect(drag.bottom == 547)
        drag.forgetEnd(new)
        #expect(drag.bottom == .infinity)
    }

    @Test func aDropMovesOnlyWhereTheLineShows() {
        let drag = FolderDrag()
        let (a, b) = (UUID(), UUID())
        _ = drag.start(a)
        #expect(drag.drop() == nil)
        _ = drag.start(a)
        drag.show(.before(b))
        let drop = drag.drop()
        #expect(drop?.id == a && drop?.landing == .before(b))
        #expect(drag.dragged == nil && drag.landing == nil)
    }
}
