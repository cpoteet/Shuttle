import SwiftUI

// See docs/notes/implementation-notes.md#composer-menus
@Observable final class SubmenuHover<Side: Hashable> {
    private enum Pointer {
        case away
        case row(opens: Side?)
    }

    private(set) var side: Side?
    /// In the menu's coordinate space.
    @ObservationIgnored var submenuFrame: CGRect?

    @ObservationIgnored private let openDelay: Duration
    @ObservationIgnored private let restDelay: Duration
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void
    @ObservationIgnored private var pointer = Pointer.away
    @ObservationIgnored private var lastPoint: CGPoint?
    /// After a click, a key or a command, the pointer has no say until it moves.
    @ObservationIgnored private var waitsForMove = false
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(openDelay: Duration = .milliseconds(80), restDelay: Duration = .milliseconds(200),
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.openDelay = openDelay
        self.restDelay = restDelay
        self.sleep = sleep
    }

    /// The pointer is on a row; nil for a row without a submenu.
    func entered(opening side: Side?) {
        pointer = .row(opens: side)
        if !waitsForMove { startTimer() }
    }

    func moved(to point: CGPoint) {
        guard let last = lastPoint else {
            lastPoint = point
            return
        }
        guard point.isMove(from: last) else { return }
        lastPoint = point
        if waitsForMove {
            waitsForMove = false
            startTimer()
        } else if timer != nil, isTowardSubmenu(from: last, to: point) {
            startTimer()
        }
    }

    func enteredSubmenu() {
        left()
    }

    func left() {
        pointer = .away
        lastPoint = nil
        stopTimer()
    }

    /// A click, a key or a command.
    func open(_ side: Side?) {
        stopTimer()
        waitsForMove = true
        if self.side != side { self.side = side }
    }

    /// The menu closed.
    func reset() {
        open(nil)
        left()
        waitsForMove = false
    }

    private func startTimer() {
        stopTimer()
        guard case .row(let target) = pointer, target != side else { return }
        let delay = side == nil ? openDelay : restDelay
        timer = Task { [weak self, sleep] in
            try? await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            timer = nil
            side = target
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    /// In the triangle from the last point to the two corners of the submenu's near edge.
    private func isTowardSubmenu(from last: CGPoint, to point: CGPoint) -> Bool {
        guard side != nil, let submenuFrame else { return false }
        let edge = last.x < submenuFrame.midX ? submenuFrame.minX : submenuFrame.maxX
        let progress = (point.x - last.x) / (edge - last.x)
        guard progress > 0, progress <= 1 else { return false }
        let top = last.y + (submenuFrame.minY - last.y) * progress
        let bottom = last.y + (submenuFrame.maxY - last.y) * progress
        return (top...bottom).contains(point.y)
    }
}

extension CGPoint {
    /// Less than a point is a resting hand, or the same place measured again after a layout.
    nonisolated func isMove(from last: CGPoint) -> Bool {
        hypot(x - last.x, y - last.y) >= 1
    }
}

// MARK: - Views

private nonisolated let menuPairSpace = "menuPair"

/// A menu's card with its submenu's card beside it, both standing on the same line.
struct MenuWithSubmenu<Row: Hashable, Side: Hashable, Menu: View, Submenu: View>: View {
    private enum Card: Hashable {
        case menu
        case submenu(Side)
    }

    let hover: SubmenuHover<Side>
    let pointer: MenuPointer<Row, Side>
    /// The submenu shown.
    let side: Side?
    let submenuEdge: HorizontalEdge
    /// The pointer moved, in either card.
    let onPointerMove: () -> Void
    @ViewBuilder let menu: Menu
    @ViewBuilder let submenu: (Side) -> Submenu
    @State private var frames: [Card: CGRect] = [:]
    @State private var last: (card: Card, point: CGPoint)?

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if submenuEdge == .leading, let side { card(of: side) }
            menu
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(menuPairSpace)) } action: {
                    frames[.menu] = $0
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        hover.moved(to: point)
                        track(point, in: .menu)
                    case .ended:
                        hover.left()
                    }
                }
            if submenuEdge == .trailing, let side { card(of: side) }
        }
        .coordinateSpace(.named(menuPairSpace))
        .onChange(of: submenuFrame) { hover.submenuFrame = $1 }
    }

    private func card(of side: Side) -> some View {
        submenu(side)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(menuPairSpace)) } action: {
                frames[.submenu(side)] = $0
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hover.enteredSubmenu()
                    pointer.enteredSubmenu(side)
                    track(point, in: .submenu(side))
                case .ended:
                    pointer.leftSubmenu(side)
                }
            }
            .id(side)
    }

    /// A submenu on its way out still reports its frame, so each has its own.
    private var submenuFrame: CGRect? {
        guard let side, let menu = frames[.menu], let submenu = frames[.submenu(side)] else { return nil }
        return submenu.offsetBy(dx: -menu.minX, dy: -menu.minY)
    }

    /// A card that appears under a resting pointer reports a point too, so only a second one can be a move.
    private func track(_ point: CGPoint, in card: Card) {
        if let last, last.card == card {
            guard point.isMove(from: last.point) else { return }
            onPointerMove()
        }
        last = (card, point)
    }
}

extension View {
    /// Reports the pointer on this row; `side` is the submenu it opens, if any.
    func menuRow<Row: Hashable, Side: Hashable>(_ row: Row, opens side: Side?, _ hover: SubmenuHover<Side>,
                                                _ pointer: MenuPointer<Row, Side>) -> some View {
        onHover { isInside in
            guard isInside else { return pointer.left(row) }
            pointer.entered(row)
            hover.entered(opening: side)
        }
    }
}
