import AppKit
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
struct MenuKeysTests {
    private enum Row {
        case files
        case commands
        case modes
        case fast
    }

    private enum Side {
        case commands
        case modes
    }

    private typealias Keys = MenuKeys<Row, Side>

    /// A menu as its view runs it: what a press leaves open is what the next one starts from.
    @MainActor private struct Menu {
        var keys = Keys()
        var side: Side?
        var rows: [(row: Row, side: Side?)] = [(.files, nil), (.commands, .commands), (.modes, .modes), (.fast, nil)]
        var counts: [Side: Int] = [.commands: 3, .modes: 2]
        let pointer = MenuPointer<Row, Side>()

        @discardableResult mutating func press(_ key: MenuKey) -> Keys.Result {
            let counts = counts
            let press = keys.press(key, rows: rows, openSide: side, pointer: pointer.place) { counts[$0] ?? 0 }
            side = press.openSide
            return press.result
        }
    }

    // MARK: - Rows

    @Test func upAndDownWrap() {
        var menu = Menu()
        #expect(menu.press(.down) == .used)
        #expect(menu.keys.row == .files)
        menu.press(.up)
        #expect(menu.keys.row == .fast)
        menu.press(.down)
        #expect(menu.keys.row == .files)

        var fresh = Menu()
        fresh.press(.up)
        #expect(fresh.keys.row == .fast)
    }

    @Test func aMenuWithoutRowsIgnoresKeys() {
        var menu = Menu(rows: [])
        for key in [MenuKey.up, .down, .left, .right, .confirm] { #expect(menu.press(key) == .ignored) }
        #expect(menu.keys == Keys())
    }

    @Test func aRowThatWentAwayStartsOver() {
        var menu = Menu()
        menu.press(.up)
        menu.rows.removeLast()
        menu.press(.down)
        #expect(menu.keys.row == .files)
    }

    @Test func movingOnClosesTheSubmenuOfTheRowLeft() {
        var menu = Menu(side: .commands)
        menu.press(.down)
        #expect(menu.keys.row == .modes)
        #expect(menu.side == nil)
    }

    // MARK: - Submenus

    @Test func rightOpensAndMovesInAndLeftComesBack() {
        var menu = Menu()
        menu.press(.down)
        menu.press(.down)
        #expect(menu.side == nil)
        #expect(menu.press(.right) == .used)
        #expect(menu.side == .commands)
        #expect(menu.keys.submenuRow == 0)

        menu.press(.up)
        #expect(menu.keys.submenuRow == 2)
        menu.press(.down)
        #expect(menu.keys.submenuRow == 0)
        #expect(menu.keys.row == .commands)

        #expect(menu.press(.left) == .used)
        #expect(menu.side == nil)
        #expect(menu.keys.submenuRow == nil)
        #expect(menu.keys.row == .commands)
        #expect(menu.press(.left) == .ignored)
    }

    @Test func rightEntersASubmenuThePointerOpened() {
        var menu = Menu(side: .modes)
        #expect(menu.press(.right) == .used)
        #expect(menu.side == .modes)
        #expect(menu.keys.row == .modes)
        #expect(menu.keys.submenuRow == 0)
    }

    @Test func rightOnARowWithoutASubmenuDoesNothing() {
        var menu = Menu()
        menu.press(.down)
        #expect(menu.press(.right) == .ignored)
        #expect(menu.side == nil)
        #expect(menu.keys.row == .files)
    }

    @Test func anEmptySubmenuOpensWithoutARow() {
        var menu = Menu(counts: [:])
        menu.press(.down)
        menu.press(.down)
        menu.press(.right)
        #expect(menu.side == .commands)
        #expect(menu.keys.submenuRow == nil)
        #expect(menu.press(.confirm) == .used)
        menu.press(.left)
        #expect(menu.side == nil)
    }

    @Test func aSubmenuThePointerClosedOrSwitchedTakesNoKeys() {
        var closed = Menu()
        closed.press(.down)
        closed.press(.down)
        closed.press(.right)
        closed.side = nil
        closed.press(.down)
        #expect(closed.keys.submenuRow == nil)
        #expect(closed.keys.row == .modes)

        var switched = Menu()
        switched.press(.down)
        switched.press(.down)
        switched.press(.right)
        switched.side = .modes
        #expect(switched.press(.confirm) != .pickInSubmenu(.modes, 0))
    }

    @Test func aSubmenuRowThatWentAwayStartsOver() {
        func menu() -> Menu {
            var menu = Menu(side: .commands)
            menu.press(.right)
            menu.press(.up)
            menu.counts[.commands] = 2
            return menu
        }
        var confirm = menu()
        #expect(confirm.press(.confirm) == .used)
        #expect(confirm.keys.submenuRow == 0)

        var down = menu()
        down.press(.down)
        #expect(down.keys.submenuRow == 0)

        var up = menu()
        up.press(.up)
        #expect(up.keys.submenuRow == 1)
    }

    // MARK: - Return

    @Test func returnPicks() {
        var menu = Menu()
        #expect(menu.press(.confirm) == .ignored)
        menu.press(.down)
        #expect(menu.press(.confirm) == .pick(.files))

        menu.press(.down)
        #expect(menu.press(.confirm) == .used)
        #expect(menu.side == .commands)
        #expect(menu.keys.submenuRow == 0)
        menu.press(.down)
        #expect(menu.press(.confirm) == .pickInSubmenu(.commands, 1))
    }

    // MARK: - Starting where the pointer is

    @Test func theKeysStartAtTheRowUnderThePointer() {
        var down = Menu()
        down.pointer.entered(.commands)
        down.press(.down)
        #expect(down.keys.row == .modes)

        var up = Menu()
        up.pointer.entered(.commands)
        up.press(.up)
        #expect(up.keys.row == .files)

        var right = Menu()
        right.pointer.entered(.commands)
        #expect(right.press(.right) == .used)
        #expect(right.side == .commands)
        #expect(right.keys.submenuRow == 0)

        var confirm = Menu()
        confirm.pointer.entered(.fast)
        #expect(confirm.press(.confirm) == .pick(.fast))
    }

    @Test func theRowUnderThePointerComesBeforeTheOneWithTheOpenSubmenu() {
        var menu = Menu(side: .commands)
        menu.pointer.entered(.fast)
        #expect(menu.press(.confirm) == .pick(.fast))
    }

    @Test func theKeysStartAtTheSubmenuRowUnderThePointer() {
        func menu() -> Menu {
            let menu = Menu(side: .commands)
            menu.pointer.enteredSubmenu(.commands)
            menu.pointer.hover(true, at: 1, of: .commands)
            return menu
        }
        var down = menu()
        #expect(down.press(.down) == .used)
        #expect(down.side == .commands)
        #expect(down.keys.row == .commands)
        #expect(down.keys.submenuRow == 2)

        var up = menu()
        up.press(.up)
        #expect(up.keys.submenuRow == 0)

        var confirm = menu()
        #expect(confirm.press(.confirm) == .pickInSubmenu(.commands, 1))

        var left = menu()
        #expect(left.press(.left) == .used)
        #expect(left.side == nil)
        #expect(left.keys.row == .commands)
        left.press(.down)
        #expect(left.keys.row == .modes)
    }

    @Test func betweenASubmenusRowsTheKeysStartAtItsFirst() {
        var menu = Menu(side: .commands)
        menu.pointer.enteredSubmenu(.commands)
        menu.press(.down)
        #expect(menu.side == .commands)
        #expect(menu.keys.submenuRow == 0)
    }

    @Test func theKeysKeepTheirOwnRowUntilThePointerMoves() {
        var menu = Menu()
        menu.pointer.entered(.files)
        menu.press(.down)
        menu.press(.down)
        #expect(menu.keys.row == .modes)
        menu.keys = Keys()
        menu.press(.down)
        #expect(menu.keys.row == .commands)
    }

    @Test func aRowThatCannotBePickedIsNoStart() {
        var menu = Menu(rows: [(.files, nil), (.commands, .commands)])
        menu.pointer.entered(.fast)
        #expect(menu.press(.confirm) == .ignored)
        menu.press(.down)
        #expect(menu.keys.row == .files)
    }

    @Test func aSubmenuThatClosedUnderThePointerIsNoStart() {
        var menu = Menu()
        menu.pointer.hover(true, at: 1, of: .commands)
        menu.press(.down)
        #expect(menu.keys.row == .files)
        #expect(menu.keys.submenuRow == nil)
    }

    @Test func aSubmenuACommandOpenedHasTheKeys() {
        func menu() -> Menu {
            var menu = Menu(side: .commands)
            menu.pointer.entered(.fast)
            menu.keys.enter(.commands, rows: menu.rows)
            #expect(menu.keys.row == .commands)
            #expect(menu.keys.submenuRow == nil)
            return menu
        }
        var down = menu()
        #expect(down.press(.down) == .used)
        #expect(down.side == .commands)
        #expect(down.keys.submenuRow == 0)

        var up = menu()
        up.press(.up)
        #expect(up.keys.submenuRow == 2)

        var confirm = menu()
        #expect(confirm.press(.confirm) == .used)
        #expect(confirm.keys.submenuRow == 0)

        var left = menu()
        #expect(left.press(.left) == .used)
        #expect(left.side == nil)
        #expect(left.keys.row == .commands)
        left.press(.down)
        #expect(left.keys.row == .modes)
    }

    // MARK: - Where the pointer is

    @Test func enteringARowBeforeLeavingTheLastOneCounts() {
        let pointer = MenuPointer<Row, Side>()
        pointer.entered(.files)
        pointer.entered(.commands)
        pointer.left(.files)
        #expect(pointer.place == .row(.commands))
        pointer.left(.commands)
        #expect(pointer.place == nil)

        pointer.hover(true, at: 0, of: .commands)
        pointer.enteredSubmenu(.commands)
        #expect(pointer.place == .submenu(.commands, 0))
        pointer.hover(true, at: 1, of: .commands)
        pointer.hover(false, at: 0, of: .commands)
        #expect(pointer.place == .submenu(.commands, 1))
        pointer.hover(false, at: 1, of: .commands)
        #expect(pointer.place == .submenu(.commands, nil))

        pointer.entered(.modes)
        pointer.leftSubmenu(.commands)
        #expect(pointer.place == .row(.modes))
        pointer.enteredSubmenu(.modes)
        pointer.leftSubmenu(.commands)
        #expect(pointer.place == .submenu(.modes, nil))
        pointer.leftSubmenu(.modes)
        #expect(pointer.place == nil)
        pointer.entered(.files)
        pointer.reset()
        #expect(pointer.place == nil)
    }

    // MARK: - Key presses

    private static func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [.function, .numericPad],
                            isRepeat: Bool = false) -> MenuKey? {
        let characters = String(UnicodeScalar(code).map(Character.init) ?? " ")
        return MenuKeyPress(characters: characters, modifiers: modifiers, isRepeat: isRepeat).menuKey
    }

    @Test func arrowsAndReturnAreMenuKeys() {
        #expect(Self.key(NSUpArrowFunctionKey) == .up)
        #expect(Self.key(NSDownArrowFunctionKey) == .down)
        #expect(Self.key(NSLeftArrowFunctionKey) == .left)
        #expect(Self.key(NSRightArrowFunctionKey) == .right)
        #expect(Self.key(NSCarriageReturnCharacter, []) == .confirm)
        #expect(Self.key(NSEnterCharacter, [.numericPad]) == .confirm)
        #expect(Self.key(NSDownArrowFunctionKey, [.function, .command]) == nil)
        #expect(Self.key(NSUpArrowFunctionKey, [.function, .option]) == nil)
        #expect(MenuKeyPress(characters: "3", modifiers: []).menuKey == nil)
    }

    @Test func aHeldReturnPicksNothing() {
        #expect(Self.key(NSCarriageReturnCharacter, [], isRepeat: true) == nil)
        #expect(Self.key(NSDownArrowFunctionKey, isRepeat: true) == .down)
    }

    // MARK: - The menus' rows

    @Test func thePlusMenuListsItsRows() {
        #expect(PlusMenuItem.rows(nil).map(\.row) == [.addFiles, .addFolder, .toolServers, .slashCommands])
        #expect(PlusMenuItem.rows(nil).map(\.side) == [nil, nil, .toolServers, .slashCommands])
    }

    @Test func aMissingPieceCannotBeTurnedOnButCanBeTurnedOff() {
        func rows(_ state: AppControlState?, isOn: Bool) -> [PlusMenuItem] {
            PlusMenuItem.rows(MacAppsChoice(state: state, isOn: isOn)).map(\.row)
        }
        let all: [PlusMenuItem] = [.addFiles, .addFolder, .toolServers, .macApps, .slashCommands]
        #expect(rows(.ready, isOn: false) == all && rows(nil, isOn: false) == all)
        #expect(!rows(.missing("Needs it"), isOn: false).contains(.macApps))
        #expect(rows(.missing("Needs it"), isOn: true) == all)
    }

    @Test func theRowSaysWhatItWaitsFor() {
        #expect(MacAppsChoice(state: .ready, isOn: false).detail == "Uses your Mac’s apps")
        #expect(MacAppsChoice(state: .ready, isOn: true).detail == "Only in this session")
        #expect(MacAppsChoice(state: .ready, isOn: true, waiting: .reply).detail == "After this reply")
        #expect(MacAppsChoice(state: .missing("Needs it"), isOn: false).detail == "Needs it")
    }

    private static func picker(more: Bool, levels: [String], fast: Bool) -> ModelMenuItems {
        func model(_ id: String) -> ModelOption {
            ModelOption(id: id, displayName: id, summary: nil, resolvedID: nil, effortLevels: levels,
                        supportsFast: fast, isRecommended: false)
        }
        return ModelMenuItems(groups: [ModelGroup(engine: .claude, title: "Agent", current: [model("a"), model("b")],
                                                  more: more ? [model("c")] : [])],
                              current: "a", engine: .claude, isLocked: false)
    }

    @Test func disabledAndHiddenPickerRowsAreSkipped() {
        let full = Self.picker(more: true, levels: ["low", "high"], fast: true)
        #expect(ModelPickerItem.rows(full, fastUnavailableReason: nil).map(\.row)
            == [.model("claude/a"), .model("claude/b"), .effort, .more, .fast])
        #expect(ModelPickerItem.rows(full, fastUnavailableReason: "").map(\.side) == [nil, nil, .effort, .more, nil])
        #expect(ModelPickerItem.rows(full, fastUnavailableReason: "Off for this plan").map(\.row).last == .more)
        let bare = Self.picker(more: false, levels: [], fast: false)
        #expect(ModelPickerItem.rows(bare, fastUnavailableReason: nil).map(\.row)
            == [.model("claude/a"), .model("claude/b")])
    }

    @Test func theCommandListsRowsAreInTheOrderShown() {
        func command(_ name: String, _ group: CommandGroup, isAvailable: Bool = true) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: nil, aliases: [], isAvailable: isAvailable,
                         group: group)
        }
        let commands = [command("skill", .skill), command("hidden", .command, isAvailable: false),
                        command("plugin", .plugin), command("compact", .command)]
        #expect(SlashTabs(commands).shown.map(\.name) == ["compact", "skill", "plugin"])
    }
}
