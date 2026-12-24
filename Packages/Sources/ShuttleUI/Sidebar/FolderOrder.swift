import SwiftUI
import UniformTypeIdentifiers

// See docs/notes/implementation-notes.md#folder-order
nonisolated enum FolderOrder {
    enum Landing: Equatable {
        case before(UUID)
        case end

        var next: UUID? {
            if case .before(let id) = self { id } else { nil }
        }
    }

    /// A folder's heading and the rows under it.
    struct Block {
        let id: UUID
        let rows: Int
    }

    private static let heading = SidebarMetrics.folderGap + SidebarMetrics.folderRow

    /// `row` 0 is the heading and `y` is from that row's top; nil where `dragged` already is.
    static func landing(of dragged: UUID, over id: UUID, row: Int, y: CGFloat, in blocks: [Block]) -> Landing? {
        guard let from = blocks.firstIndex(where: { $0.id == dragged }),
              let over = blocks.firstIndex(where: { $0.id == id }) else { return nil }
        var edges: [CGFloat] = [0]
        for block in blocks {
            edges.append(edges[edges.count - 1] + heading + CGFloat(block.rows) * SidebarMetrics.folderRow)
        }
        let above = row == 0 ? 0 : heading + CGFloat(row - 1) * SidebarMetrics.folderRow
        let pointer = edges[over] + above + y
        guard let nearest = edges.indices.min(by: { abs(edges[$0] - pointer) < abs(edges[$1] - pointer) }),
              nearest != from, nearest != from + 1 else { return nil }
        return nearest < blocks.count ? .before(blocks[nearest].id) : .end
    }

    static func up(_ id: UUID, in ids: [UUID]) -> Landing? {
        guard let index = ids.firstIndex(of: id), index > 0 else { return nil }
        return .before(ids[index - 1])
    }

    static func down(_ id: UUID, in ids: [UUID]) -> Landing? {
        guard let index = ids.firstIndex(of: id), index + 1 < ids.count else { return nil }
        return index + 2 < ids.count ? .before(ids[index + 2]) : .end
    }
}

// MARK: - Drag

@MainActor @Observable
final class FolderDrag {
    static let type = UTType(exportedAs: "com.siolon.shuttle.sidebar-folder")

    /// Where the line shows.
    private(set) var landing: FolderOrder.Landing?
    private(set) var dragged: UUID?
    /// Where the last folder's rows end, in the window; infinite while that is out of view.
    var bottom: CGFloat { end?.y ?? .infinity }
    private var end: (row: Row, y: CGFloat)?

    struct Row: Equatable {
        let folder: UUID
        let index: Int
    }

    func start(_ id: UUID) -> NSItemProvider {
        dragged = id
        landing = nil
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) {
            $0(Data(), nil)
            return nil
        }
        return provider
    }

    func show(_ landing: FolderOrder.Landing?) {
        if self.landing != landing { self.landing = landing }
    }

    func noteEnd(_ row: Row, at y: CGFloat) { end = (row, y) }

    func forgetEnd(_ row: Row) {
        if end?.row == row { end = nil }
    }

    func drop() -> (id: UUID, landing: FolderOrder.Landing)? {
        defer {
            dragged = nil
            landing = nil
        }
        guard let dragged, let landing else { return nil }
        return (dragged, landing)
    }
}

/// What a folder's rows need to take a drop.
struct FolderDropArea {
    let id: UUID
    let isLast: Bool
    let drag: FolderDrag
    let landing: (_ row: Int, _ y: CGFloat) -> FolderOrder.Landing?
    let onDrop: () -> Bool
}

private struct FolderDropDelegate: DropDelegate {
    let drag: FolderDrag
    let landing: (CGFloat) -> FolderOrder.Landing?
    let onDrop: () -> Bool

    func validateDrop(info: DropInfo) -> Bool { drag.dragged != nil }

    func dropEntered(info: DropInfo) { show(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        show(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { drag.show(nil) }

    func performDrop(info: DropInfo) -> Bool {
        show(info)
        return onDrop()
    }

    private func show(_ info: DropInfo) { drag.show(landing(info.location.y)) }
}

private struct FolderDropLine: View {
    let drag: FolderDrag
    let landing: FolderOrder.Landing

    var body: some View {
        if drag.landing == landing {
            Capsule()
                .fill(ActivityPalette.accent)
                .frame(height: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The space under the last folder, which the list itself takes no drops in. There once a drag has begun.
struct FolderDropFloor: View {
    let drag: FolderDrag
    let landing: () -> FolderOrder.Landing?
    let onDrop: () -> Bool

    var body: some View {
        if drag.dragged != nil {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                let height = min(frame.maxY - drag.bottom, frame.height)
                if height > 0 {
                    Color.clear
                        .contentShape(Rectangle())
                        .onDrop(of: [FolderDrag.type], delegate: FolderDropDelegate(
                            drag: drag, landing: { _ in landing() }, onDrop: onDrop))
                        .frame(height: height)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
    }
}

extension View {
    func folderHeadingDrop(_ area: FolderDropArea, isClosed: Bool) -> some View {
        overlay(alignment: .top) { FolderDropLine(drag: area.drag, landing: .before(area.id)) }
            .folderDrop(area, row: 0, isBottom: isClosed)
    }

    /// `row` 1 is the first under the heading.
    @ViewBuilder
    func folderRowDrop(_ area: FolderDropArea?, row: Int, of count: Int) -> some View {
        if let area { folderDrop(area, row: row, isBottom: row == count) } else { self }
    }

    private func folderDrop(_ area: FolderDropArea, row: Int, isBottom: Bool) -> some View {
        let isEnd = area.isLast && isBottom
        let end = FolderDrag.Row(folder: area.id, index: row)
        return overlay(alignment: .bottom) {
            if isEnd { FolderDropLine(drag: area.drag, landing: .end) }
        }
        .onGeometryChange(for: CGFloat?.self) { isEnd ? $0.frame(in: .global).maxY : nil } action: {
            if let bottom = $0 { area.drag.noteEnd(end, at: bottom) } else { area.drag.forgetEnd(end) }
        }
        .onDisappear { area.drag.forgetEnd(end) }
        .onDrop(of: [FolderDrag.type], delegate: FolderDropDelegate(
            drag: area.drag, landing: { area.landing(row, $0) }, onDrop: area.onDrop))
    }

    @ViewBuilder
    func folderDrag(_ drag: FolderDrag, id: UUID, isOn: Bool) -> some View {
        if isOn { onDrag { drag.start(id) } } else { self }
    }
}
