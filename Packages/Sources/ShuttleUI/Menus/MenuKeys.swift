nonisolated enum MenuKey: Equatable {
    case up
    case down
    case left
    case right
    case confirm
}

nonisolated enum MenuPlace<Row: Hashable, Side: Hashable>: Equatable {
    case row(Row)
    /// nil between the submenu's rows.
    case submenu(Side, Int?)
}

/// Where the arrow keys are in a menu; `rows` leaves out what can't be picked.
nonisolated struct MenuKeys<Row: Hashable, Side: Hashable>: Equatable {
    enum Result: Equatable {
        case used
        case pick(Row)
        case pickInSubmenu(Side, Int)
        case ignored
    }

    private(set) var row: Row?
    /// Set while the keys are on a row in the submenu of `row`.
    private(set) var submenuRow: Int?
    private var isInSubmenu = false

    /// Puts the keys in the open submenu, on none of its rows yet.
    mutating func enter(_ side: Side, rows: [(row: Row, side: Side?)]) {
        row = rows.first { $0.side == side }?.row
        submenuRow = nil
        isInSubmenu = row != nil
    }

    /// Without a row of their own the keys start at `pointer`, else at the row whose submenu is open.
    mutating func press(_ key: MenuKey, rows: [(row: Row, side: Side?)], openSide: Side?,
                        pointer: MenuPlace<Row, Side>? = nil,
                        submenuCount: (Side) -> Int) -> (result: Result, openSide: Side?) {
        if !rows.contains(where: { $0.row == row }) { start(at: pointer, rows: rows, openSide: openSide) }
        let current = rows.firstIndex { $0.row == row }
            ?? openSide.flatMap { open in rows.firstIndex { $0.side == open } }
        let currentSide = current.flatMap { rows[$0].side }
        if isInSubmenu, let openSide, openSide == currentSide, submenuCount(openSide) > 0 {
            return pressInSubmenu(key, side: openSide, count: submenuCount(openSide))
        }
        leaveSubmenu()

        switch key {
        case .up, .down:
            guard !rows.isEmpty else { return (.ignored, openSide) }
            let next = Self.step(key, from: current, count: rows.count)
            row = rows[next].row
            return (.used, openSide == rows[next].side ? openSide : nil)
        case .right, .confirm:
            guard let current else { return (.ignored, openSide) }
            if let currentSide {
                enter(currentSide, rows: rows)
                submenuRow = submenuCount(currentSide) > 0 ? 0 : nil
                return (.used, currentSide)
            }
            return (key == .confirm ? .pick(rows[current].row) : .ignored, openSide)
        case .left:
            guard openSide != nil else { return (.ignored, nil) }
            row = current.map { rows[$0].row }
            return (.used, nil)
        }
    }

    private mutating func start(at pointer: MenuPlace<Row, Side>?, rows: [(row: Row, side: Side?)],
                                openSide: Side?) {
        self = MenuKeys()
        switch pointer {
        case .row(let pointed) where rows.contains { $0.row == pointed }:
            row = pointed
        case .submenu(let side, let index) where side == openSide:
            enter(side, rows: rows)
            submenuRow = index
        default:
            break
        }
    }

    private mutating func pressInSubmenu(_ key: MenuKey, side: Side,
                                         count: Int) -> (result: Result, openSide: Side?) {
        let index = submenuRow.flatMap { $0 < count ? $0 : nil }
        switch key {
        case .up, .down:
            submenuRow = Self.step(key, from: index, count: count)
        case .left:
            leaveSubmenu()
            return (.used, nil)
        case .right, .confirm:
            submenuRow = index ?? 0
            if key == .confirm, let index { return (.pickInSubmenu(side, index), side) }
        }
        return (.used, side)
    }

    private mutating func leaveSubmenu() {
        submenuRow = nil
        isInSubmenu = false
    }

    private static func step(_ key: MenuKey, from index: Int?, count: Int) -> Int {
        guard let index else { return key == .up ? count - 1 : 0 }
        return (index + (key == .up ? count - 1 : 1)) % count
    }
}

/// Where the pointer rests in a menu; a row or card can be entered before the last one is left.
final class MenuPointer<Row: Hashable, Side: Hashable> {
    private(set) var place: MenuPlace<Row, Side>?

    func entered(_ row: Row) {
        place = .row(row)
    }

    func left(_ row: Row) {
        if place == .row(row) { place = nil }
    }

    func enteredSubmenu(_ side: Side) {
        if !isInSubmenu(side) { place = .submenu(side, nil) }
    }

    func leftSubmenu(_ side: Side) {
        if isInSubmenu(side) { place = nil }
    }

    /// `isInside`: the pointer entered or left that row of the submenu.
    func hover(_ isInside: Bool, at index: Int, of side: Side) {
        if isInside {
            place = .submenu(side, index)
        } else if place == .submenu(side, index) {
            place = .submenu(side, nil)
        }
    }

    /// The submenu shows other rows.
    func forgetRow(of side: Side) {
        if isInSubmenu(side) { place = .submenu(side, nil) }
    }

    func reset() {
        place = nil
    }

    private func isInSubmenu(_ side: Side) -> Bool {
        if case .submenu(side, _) = place { return true }
        return false
    }
}
