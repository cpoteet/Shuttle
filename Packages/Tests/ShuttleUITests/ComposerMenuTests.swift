import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

/// Lays out the menus and drives the menu panel in a window; no Finder, Terminal or open panel is used.
@MainActor @Suite(.serialized)
struct ComposerMenuTests {
    private static let modes = ClaudeEngine().descriptor.capabilities.permissionModes
    private static let catalog = ReportedClaudeCatalog.catalog

    // MARK: - Placement

    @Test func leadingMenuOpensAboveItsAnchor() {
        let frame = MenuPlacement.frame(size: CGSize(width: 252, height: 160),
                                        anchor: CGRect(x: 100, y: 100, width: 32, height: 32),
                                        edge: .leading, gap: 6, visible: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(frame == CGRect(x: 100, y: 138, width: 252, height: 160))
    }

    @Test func trailingMenuEndsAtItsAnchorsTrailingEdge() {
        let frame = MenuPlacement.frame(size: CGSize(width: 268, height: 200),
                                        anchor: CGRect(x: 900, y: 50, width: 120, height: 28),
                                        edge: .trailing, gap: 4, visible: CGRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(frame == CGRect(x: 752, y: 82, width: 268, height: 200))
    }

    @Test func menuStaysOnScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let right = MenuPlacement.frame(size: CGSize(width: 300, height: 100),
                                        anchor: CGRect(x: 900, y: 100, width: 40, height: 28),
                                        edge: .leading, gap: 4, visible: visible)
        #expect(right.maxX == 1000)
        let tall = MenuPlacement.frame(size: CGSize(width: 200, height: 400),
                                       anchor: CGRect(x: 10, y: 400, width: 40, height: 28),
                                       edge: .leading, gap: 4, visible: visible)
        #expect(tall.maxY == 396)
    }

    @Test func aGrowingMenuIsKeptToTheRoomAboveItsAnchor() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let low = CGRect(x: 10, y: 60, width: 40, height: 28)
        #expect(MenuPlacement.room(anchor: low, gap: 4, visible: visible) == 508)
        let high = CGRect(x: 10, y: 500, width: 40, height: 28)
        #expect(MenuPlacement.room(anchor: high, gap: 4, visible: visible) == 496)
        #expect(MenuPlacement.room(anchor: low, gap: 4, visible: nil) == .infinity)
    }

    // MARK: - Modes

    @Test func currentModeIsCheckedAndNamed() {
        let items = PermissionModeItems(modes: Self.modes, current: "plan")
        #expect(items.currentID == "plan")
        #expect(items.currentName == "Plan")
        #expect(items.modes.map(\.name) == ["Manual", "Accept edits", "Plan", "Auto", "Bypass permissions"])
    }

    @Test func noReportedModeShowsNoneAndAnUnknownOneItsID() {
        #expect(PermissionModeItems(modes: Self.modes, current: nil).currentID == nil)
        #expect(PermissionModeItems(modes: Self.modes, current: nil).currentName == "")
        let unknown = PermissionModeItems(modes: Self.modes, current: "dontAsk")
        #expect(unknown.currentID == nil)
        #expect(unknown.currentName == "dontAsk")
    }

    @Test func withoutAFolderClaudesModeMenuHasManualAndPlan() {
        let engine = ClaudeEngine()
        let start = engine.descriptor.capabilities.noFolderModes.first
        for catalog in [engine.descriptor.bundledCatalog, Self.catalog] {
            func items(hasNoFolder: Bool) -> PermissionModeItems {
                let controller = SessionController(engine: engine, request: SessionRequest(
                    folder: FileManager.default.temporaryDirectory, permissionMode: start, hasNoFolder: hasNoFolder))
                return PermissionModeItems(modes: controller.permissionModes(in: catalog.withoutFolderCommands),
                                           current: controller.permissionMode)
            }
            #expect(items(hasNoFolder: true).modes.map(\.name) == ["Manual", "Plan"])
            #expect(items(hasNoFolder: true).currentName == "Manual")
            #expect(items(hasNoFolder: false).modes.count == Self.modes.count)
        }
    }

    // MARK: - Layout

    private static func size(_ view: some View) -> CGSize {
        let host = NSHostingView(rootView: view.fixedSize())
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test func plusMenuIsTwoHundredFiftyTwoWideAndSubmenusSitBesideIt() {
        func content(_ side: PlusMenuSide?) -> some View {
            PlusMenuContent(side: side, commands: Self.catalog.commands, actions: .init())
        }
        let plain = Self.size(content(nil))
        #expect(plain.width == 252)
        #expect((124...142).contains(plain.height))
        let withCommands = Self.size(content(.slashCommands))
        #expect(withCommands.width == 578)
        #expect(withCommands.height > plain.height)
    }

    @Test func modelPickerAndFolderMenuLayOut() {
        let items = ModelMenuItems(groups: [ModelGroup(engine: .claude, title: "Claude",
                                                       current: Self.catalog.current)],
                                   current: "opus", engine: .claude, isLocked: false)
        let picker = ModelPickerContent(items: items, effort: "high", fastMode: true, fastUnavailableReason: nil,
                                        side: nil, actions: .init())
        let pickerSize = Self.size(picker)
        #expect(pickerSize.width == 268)
        #expect(pickerSize.height > 200)
        let effort = ModelPickerContent(items: items, effort: "high", fastMode: true, fastUnavailableReason: nil,
                                        side: .effort, actions: .init())
        #expect(Self.size(effort).width > 268)

        func effortHeight(_ level: String, default defaultEffort: String?) -> CGFloat {
            let model = ModelOption(id: "m", displayName: "M", summary: nil, resolvedID: nil,
                                    effortLevels: ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"],
                                    supportsFast: false, isRecommended: false, defaultEffort: defaultEffort)
            let items = ModelMenuItems(groups: [ModelGroup(engine: .claude, title: "Claude", current: [model])],
                                       current: "m", engine: .claude, isLocked: false)
            return Self.size(ModelPickerContent(items: items, effort: level, fastMode: nil, fastUnavailableReason: nil,
                                                side: .effort, actions: .init())).height
        }
        for level in ["medium", "xhigh", "persistent"] {
            #expect(effortHeight(level, default: level) == effortHeight(level, default: nil), "\(level)")
        }

        let folder = FolderMenuItems(folder: URL(fileURLWithPath: "/work/Shuttle", isDirectory: true),
                                     place: .folder,
                                     extraFolders: [URL(fileURLWithPath: "/work/dotfiles", isDirectory: true)],
                                     recentFolders: [URL(fileURLWithPath: "/work/Studio", isDirectory: true)],
                                     isUnsent: true)
        let folderSize = Self.size(FolderMenuContent(items: folder, onAction: { _ in }, onRemoveFolder: { _ in }))
        #expect(folderSize.width == 260)
        #expect(folderSize.height > 200)

        func height(isUnsent: Bool) -> CGFloat {
            let none = FolderMenuItems(folder: URL(fileURLWithPath: "/work/Shuttle", isDirectory: true),
                                       place: .noFolder, extraFolders: [], recentFolders: [], isUnsent: isUnsent)
            return Self.size(FolderMenuContent(items: none, onAction: { _ in }, onRemoveFolder: { _ in })).height
        }
        // One row and two rows, with nothing about a folder above them.
        #expect(height(isUnsent: true) < 50)
        #expect(height(isUnsent: false) < 80)
        #expect(height(isUnsent: false) > height(isUnsent: true))
    }

    // MARK: - Panel

    private final class Probe {
        var dismissed = 0
        var keys: [Int] = []
    }

    private struct Harness: View {
        let isPresented: Bool
        let probe: Probe

        var body: some View {
            VStack {
                Spacer()
                Text("Anchor")
                    .frame(width: 80, height: 28)
                    .composerMenu(isPresented: isPresented, edge: .leading, gap: 4,
                                  onDismiss: { probe.dismissed += 1 },
                                  onKey: { key in
                                      guard let digit = key.digit else { return false }
                                      probe.keys.append(digit)
                                      return true
                                  }) {
                        ComposerMenuCard(width: 200) {
                            Text("Menu").frame(height: 60)
                        }
                    }
            }
            .frame(width: 400, height: 300)
        }
    }

    private static func settle() async {
        for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func panelOpensAboveTheAnchorAndCloses() async {
        let probe = Probe()
        let host = NSHostingView(rootView: Harness(isPresented: false, probe: probe))
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        await Self.settle()
        #expect(window.childWindows?.isEmpty ?? true)

        host.rootView = Harness(isPresented: true, probe: probe)
        await Self.settle()
        let panel = window.childWindows?.first
        #expect(panel != nil)
        if let panel {
            #expect(panel.isVisible)
            #expect(panel.frame.width == 200)
            #expect(panel.frame.minY > window.frame.minY)
            #expect(panel.frame.minY < window.frame.minY + 60)

            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: panel.windowNumber, context: nil, characters: "2",
                                       charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19)
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                                          charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
            if let key, let escape {
                #expect(MenuPanelController.handle(key) == true)
                #expect(probe.keys == [2])
                #expect(MenuPanelController.handle(escape) == true)
                #expect(probe.dismissed == 1)
            }
        }

        host.rootView = Harness(isPresented: false, probe: probe)
        await Self.settle()
        #expect(window.childWindows?.isEmpty ?? true)
        #expect(panel?.isVisible == false)
        window.close()
    }

    // MARK: - Menus in a window

    @Observable final class MenuState {
        var menu: ComposerMenu?
        var picked: [String] = []
        var buttons: [ComposerMenu: CGRect] = [:]
    }

    private static func window(_ view: some View, width: CGFloat = 680, height: CGFloat = 420) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: xAwayFromThePointer(width: width), y: 200, width: width,
                                                  height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        return window
    }

    /// A menu that opens under the Mac's real pointer would answer to it.
    private static func xAwayFromThePointer(width: CGFloat) -> CGFloat {
        guard let screen = NSScreen.main?.visibleFrame, NSEvent.mouseLocation.x < screen.midX else { return 20 }
        return screen.maxX - width - 20
    }

    private static func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = [],
                            window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private struct PickerHost: View {
        @Bindable var state: MenuState
        private let groups = [
            ModelGroup(engine: .claude, title: "Claude", current: catalog.current),
            ModelGroup(engine: EngineID(rawValue: "other"), title: "Other",
                       current: [ModelOption(id: "astra", displayName: "Astra", summary: nil, resolvedID: nil,
                                             effortLevels: [], supportsFast: false, isRecommended: false)]),
        ]

        var body: some View {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    ModelPicker(menu: $state.menu,
                                items: ModelMenuItems(groups: groups, current: "claude-opus-5-5", engine: .claude,
                                                      isLocked: false),
                                effort: "high", fastMode: false, fastUnavailableReason: nil,
                                onPickModel: { state.picked.append($0.id) },
                                onPickEffort: { state.picked.append($0) },
                                onSetFast: { _ in })
                }
            }
            .frame(width: 680, height: 420)
        }
    }

    @Test func numberKeysPickAModelWhileThePickerIsOpen() async {
        let state = MenuState()
        let window = Self.window(PickerHost(state: state))
        await Self.settle()
        let unused = Self.key("3", code: 20, window: window)
        #expect(MenuPanelController.handle(unused) == false)

        state.menu = .model
        await Self.settle()
        let panel = window.childWindows?.first
        #expect(panel != nil)
        if let panel {
            #expect(panel.frame.width == 268)
            #expect(abs(panel.frame.maxX - (window.frame.maxX - 0)) < 20)
        }
        #expect(MenuPanelController.handle(Self.key("3", code: 20, flags: .command, window: window)) == false)
        #expect(MenuPanelController.handle(Self.key("0", code: 29, window: window)) == false)
        #expect(MenuPanelController.handle(Self.key("3", code: 20, window: window)) == true)
        #expect(state.picked == ["claude/sonnet"])
        #expect(state.menu == nil)
        await Self.settle()
        #expect(window.childWindows?.isEmpty ?? true)

        state.menu = .model
        await Self.settle()
        #expect(MenuPanelController.handle(Self.key("5", code: 23, window: window)) == true)
        #expect(state.picked == ["claude/sonnet", "other/astra"])
        window.close()
    }

    private struct BoxHost: View {
        @Bindable var state: MenuState
        var commands = catalog.commands
        let drafts = ComposerDrafts()

        var body: some View {
            VStack {
                Spacer()
                MessageBox(controller: SessionController(
                               engine: ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                                    projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                                    tasksRoot: URL(fileURLWithPath: "/nonexistent")),
                               request: SessionRequest(folder: FileManager.default.temporaryDirectory)),
                           catalog: catalog, intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                           drafts: drafts, draftKey: "a", onRoute: { _ in }, onExtraFolder: { _ in }) {
                    PlusMenu(menu: $state.menu, commands: commands, onAddFiles: {}, onAddFolder: {},
                             onPickCommand: { state.picked.append($0.name) })
                } bar: {
                    ComposerBar(folderName: "Shuttle", modeName: "Auto", modelName: "Opus 5.5")
                }
            }
            .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
            .frame(width: 728, height: 420)
        }
    }

    @Test func plusMenuOpensAboveTheWholeBox() async {
        let state = MenuState()
        let drafts = BoxHost(state: state)
        drafts.drafts.draft(for: "a").text = "one\ntwo\nthree\nfour"
        let window = Self.window(drafts, width: 728)
        await Self.settle()
        state.menu = .plus()
        await Self.settle()
        let panel = window.childWindows?.first
        #expect(panel != nil)
        if let panel {
            #expect(panel.frame.width == 252)
            #expect(abs(panel.frame.minX - (window.frame.minX + 24)) <= 1)
            #expect(panel.frame.minY - window.frame.minY > 18 + 34 + 100)
        }
        state.menu = .plus(.slashCommands)
        await Self.settle()
        #expect(window.childWindows?.first?.frame.width == 578)
        state.menu = nil
        await Self.settle()
        #expect(window.childWindows?.isEmpty ?? true)
        window.close()
    }

    // MARK: - Clicks on the buttons

    private struct ButtonsHost: View {
        @Bindable var state: MenuState

        var body: some View {
            VStack {
                Spacer()
                HStack(spacing: 20) {
                    PlusMenu(menu: $state.menu, commands: catalog.commands, onAddFiles: {}, onAddFolder: {},
                             onPickCommand: { _ in })
                        .modifier(Place(menu: .plus(), state: state))
                    FolderMenu(menu: $state.menu,
                               items: FolderMenuItems(folder: URL(fileURLWithPath: "/work/Shuttle", isDirectory: true),
                                                      place: .folder, extraFolders: [], recentFolders: [],
                                                      isUnsent: true),
                               actions: FakeFolderActions(), onChangeFolder: { _ in }, onAddFolder: { _ in },
                               onRemoveFolder: { _ in }, onNoFolder: {})
                        .modifier(Place(menu: .folder, state: state))
                    PermissionModeMenu(menu: $state.menu, modes: modes, permissionMode: "auto",
                                       onPickMode: { state.picked.append($0) })
                        .modifier(Place(menu: .permissionModes, state: state))
                    ContextMeter(menu: $state.menu, usage: nil)
                        .modifier(Place(menu: .context, state: state))
                    ModelPicker(menu: $state.menu,
                                items: ModelMenuItems(groups: [ModelGroup(engine: .claude, title: "Claude",
                                                                          current: catalog.current)],
                                                      current: "opus", engine: .claude, isLocked: false),
                                effort: "high", fastMode: false, fastUnavailableReason: nil, onPickModel: { _ in },
                                onPickEffort: { _ in }, onSetFast: { _ in })
                        .modifier(Place(menu: .model, state: state))
                }
                .padding(.bottom, 20)
            }
            .frame(width: 680, height: 420)
        }

        private struct Place: ViewModifier {
            let menu: ComposerMenu
            let state: MenuState

            func body(content: Content) -> some View {
                content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.buttons[menu] = $0 }
            }
        }
    }

    private static func click(_ menu: ComposerMenu, of state: MenuState, in window: NSWindow) async throws {
        let frame = try #require(state.buttons[menu])
        await window.click(at: NSPoint(x: frame.midX, y: window.frame.height - frame.midY), throughApp: true)
        await settle()
    }

    @Test(arguments: [ComposerMenu.plus(), .folder, .permissionModes, .context, .model])
    func aSecondClickOnAButtonClosesItsMenu(_ menu: ComposerMenu) async throws {
        let state = MenuState()
        let window = Self.window(ButtonsHost(state: state))
        defer { window.close() }
        await Self.settle()
        for isOpen in [true, false, true, false] {
            try await Self.click(menu, of: state, in: window)
            #expect(state.menu == (isOpen ? menu : nil))
            #expect((window.childWindows ?? []).count == (isOpen ? 1 : 0))
        }
    }

    @Test func aSecondClickClosesTheMenuWithItsSubmenuOpen() async throws {
        let state = MenuState()
        let window = Self.window(ButtonsHost(state: state))
        defer { window.close() }
        await Self.settle()
        state.menu = .plus(.slashCommands)
        await Self.settle()
        try await Self.click(.plus(), of: state, in: window)
        #expect(state.menu == nil)
        #expect(window.childWindows?.isEmpty ?? true)
    }

    @Test func aClickOnAnotherButtonSwitchesMenus() async throws {
        let state = MenuState()
        let window = Self.window(ButtonsHost(state: state))
        defer { window.close() }
        await Self.settle()
        try await Self.click(.permissionModes, of: state, in: window)
        try await Self.click(.context, of: state, in: window)
        #expect(state.menu == .context)
        #expect(window.childWindows?.count == 1)
    }

    // MARK: - Arrow keys

    private enum Arrow {
        static let up = (String(UnicodeScalar(NSUpArrowFunctionKey)!), UInt16(126))
        static let down = (String(UnicodeScalar(NSDownArrowFunctionKey)!), UInt16(125))
        static let left = (String(UnicodeScalar(NSLeftArrowFunctionKey)!), UInt16(123))
        static let right = (String(UnicodeScalar(NSRightArrowFunctionKey)!), UInt16(124))
        static let confirm = ("\r", UInt16(36))
    }

    @discardableResult
    private static func press(_ keys: (String, UInt16)..., in window: NSWindow) -> Bool {
        keys.map { key in
            MenuPanelController.handle(Self.key(key.0, code: key.1, flags: [.function, .numericPad], window: window))
        }.allSatisfy { $0 }
    }

    @Test func arrowsAndReturnWorkInThePlusMenu() async throws {
        let state = MenuState()
        let window = Self.window(BoxHost(state: state), width: 728)
        defer { window.close() }
        await Self.settle()
        state.menu = .plus()
        await Self.settle()
        let panel = try #require(window.childWindows?.first)

        #expect(Self.press(Arrow.up, Arrow.right, in: window))
        await Self.settle()
        #expect(state.menu == .plus(.slashCommands))
        #expect(panel.frame.width == 578)
        #expect(Self.press(Arrow.left, in: window))
        await Self.settle()
        #expect(state.menu == .plus())
        #expect(panel.frame.width == 252)

        #expect(Self.press(Arrow.right, Arrow.down, Arrow.confirm, in: window))
        #expect(state.picked == ["context"])
        #expect(state.menu == nil)
        await Self.settle()
        #expect(window.childWindows?.isEmpty ?? true)

        state.menu = .plus()
        await Self.settle()
        #expect(Self.press(Arrow.confirm, in: window) == false)
        #expect(state.menu == .plus())
    }

    @Test func aCommandOpensTheListAndTheArrowsWorkInIt() async throws {
        let state = MenuState()
        let window = Self.window(BoxHost(state: state), width: 728)
        defer { window.close() }
        await Self.settle()
        for _ in 0..<2 {
            state.menu = .plus(.slashCommands)
            await Self.settle()
            #expect(window.childWindows?.first?.frame.width == 578)
            #expect(Self.press(Arrow.right, Arrow.down, Arrow.confirm, in: window))
            await Self.settle()
        }
        #expect(state.picked == ["context", "context"])
    }

    @Test func theKeysFollowThePlusMenusTab() async throws {
        let commands = [("compact", ShuttleCore.CommandGroup.command), ("commit", .skill), ("cook", .skill)].map {
            SlashCommand(name: $0.0, summary: "", argumentHint: nil, aliases: [], isAvailable: true, group: $0.1)
        }
        let state = MenuState()
        let window = Self.window(BoxHost(state: state, commands: commands), width: 728)
        defer { window.close() }
        await Self.settle()
        for _ in 0..<2 {
            state.menu = .plus(.slashCommands)
            await Self.settle()
            let panel = try #require(window.childWindows?.first)
            let height = panel.frame.height
            try await AccessibilityText.click("Skills, 2", in: panel)
            await Self.settle()
            #expect(state.menu == .plus(.slashCommands))
            #expect(panel.frame.height == height)
            #expect(Self.press(Arrow.down, Arrow.down, Arrow.confirm, in: window))
            await Self.settle()
        }
        #expect(state.picked == ["cook", "cook"])

        state.menu = .plus(.slashCommands)
        await Self.settle()
        #expect(Self.press(Arrow.down, Arrow.confirm, in: window))
        #expect(state.picked.last == "compact")
    }

    @Test func downAfterACommandGoesToTheListsFirstRow() async throws {
        let state = MenuState()
        let window = Self.window(BoxHost(state: state), width: 728)
        defer { window.close() }
        await Self.settle()
        state.menu = .plus(.slashCommands)
        await Self.settle()
        #expect(Self.press(Arrow.down, in: window))
        await Self.settle()
        #expect(state.menu == .plus(.slashCommands))
        #expect(Self.press(Arrow.confirm, in: window))
        #expect(state.picked == ["compact"])
        await Self.settle()

        state.menu = .plus(.slashCommands)
        await Self.settle()
        #expect(Self.press(Arrow.left, in: window))
        await Self.settle()
        #expect(state.menu == .plus())
    }

    @Test(arguments: [true, false]) func aKeyAndACommandInOneUpdateSettle(keyFirst: Bool) async {
        let state = MenuState()
        let window = Self.window(BoxHost(state: state), width: 728)
        defer { window.close() }
        await Self.settle()
        state.menu = .plus()
        await Self.settle()
        if keyFirst { Self.press(Arrow.up, Arrow.right, in: window) }
        state.menu = .plus(.slashCommands)
        if !keyFirst { Self.press(Arrow.up, Arrow.right, in: window) }
        await Self.settle()
        #expect(state.menu == .plus(.slashCommands))
        #expect(Self.press(Arrow.right, Arrow.confirm, in: window))
        #expect(state.picked == ["compact"])
    }

    @Test func clickingAnOpenRowKeepsItsSubmenu() async throws {
        let state = MenuState()
        let window = Self.window(BoxHost(state: state), width: 728)
        defer { window.close() }
        await Self.settle()
        state.menu = .plus()
        await Self.settle()
        let panel = try #require(window.childWindows?.first)
        let commandsRow = NSPoint(x: 100, y: 20)
        for _ in 0..<2 {
            await panel.click(at: commandsRow)
            await Self.settle()
            #expect(state.menu == .plus(.slashCommands))
            #expect(panel.frame.width == 578)
        }
    }

    @Test func rightOpensThePickersSubmenuOnItsLeft() async throws {
        let state = MenuState()
        let window = Self.window(PickerHost(state: state))
        defer { window.close() }
        await Self.settle()
        state.menu = .model
        await Self.settle()
        let panel = try #require(window.childWindows?.first)
        let closed = panel.frame

        let toEffort = Array(repeating: Arrow.down, count: 6)
        for key in toEffort { #expect(Self.press(key, in: window)) }
        #expect(Self.press(Arrow.right, in: window))
        await Self.settle()
        #expect(panel.frame.width == closed.width + 206)
        #expect(panel.frame.maxX == closed.maxX)
        #expect(Self.press(Arrow.left, in: window))
        await Self.settle()
        #expect(panel.frame == closed)

        #expect(Self.press(Arrow.right, Arrow.down, Arrow.confirm, in: window))
        #expect(state.picked == ["medium"])
        #expect(state.menu == nil)
        await Self.settle()

        state.menu = .model
        await Self.settle()
        #expect(Self.press(Arrow.down, Arrow.down, Arrow.confirm, in: window))
        #expect(state.picked == ["medium", "claude/fable"])
    }

    // MARK: - The permission modes

    private static func openModes() async -> (state: MenuState, window: NSWindow) {
        let state = MenuState()
        let window = window(ButtonsHost(state: state))
        await settle()
        state.menu = .permissionModes
        await settle()
        return (state, window)
    }

    @Test func arrowsAndReturnPickAMode() async {
        let (state, window) = await Self.openModes()
        defer { window.close() }
        #expect(Self.press(Arrow.down, Arrow.down, Arrow.confirm, in: window))
        #expect(state.picked == [Self.modes[1].id])
        #expect(state.menu == nil)
        await Self.settle()
        state.menu = .permissionModes
        await Self.settle()
        #expect(Self.press(Arrow.up, Arrow.confirm, in: window))
        #expect(state.picked == [Self.modes[1].id, Self.modes.last?.id])
    }

    /// "/permissions" and Return open it, so a second Return must not pick what happens to be under the pointer.
    @Test func returnPicksNoModeUnderARestingPointer() async {
        var keys = PermissionModeKeys()
        #expect(keys.press(.confirm, modes: ["ask", "bypass"], pointer: .row("bypass")) == .ignored)
        #expect(!keys.highlightsPointer)
        keys.pointerMoved()
        #expect(keys.highlightsPointer)
        #expect(keys.press(.confirm, modes: ["ask", "bypass"], pointer: .row("bypass")) == .pick("bypass"))

        keys = PermissionModeKeys()
        #expect(keys.press(.down, modes: ["ask", "bypass"], pointer: .row("bypass")) == .used)
        #expect(keys.row == "ask" && !keys.highlightsPointer)
        #expect(keys.press(.confirm, modes: ["ask", "bypass"], pointer: .row("bypass")) == .pick("ask"))

        let (state, window) = await Self.openModes()
        defer { window.close() }
        #expect(!Self.press(Arrow.confirm, in: window))
        #expect(state.picked.isEmpty && state.menu == .permissionModes)
    }

    // MARK: - Coming in

    @Test func aMenuIsInPlaceAtOnceAndOnlyComesInOnce() async throws {
        let state = MenuState()
        let window = Self.window(BoxHost(state: state), width: 728)
        defer { window.close() }
        await Self.settle()
        state.menu = .plus()
        for _ in 0..<50 where window.childWindows?.isEmpty ?? true { try? await Task.sleep(for: .milliseconds(1)) }
        let panel = try #require(window.childWindows?.first)
        let place = panel.frame
        #expect(panel.isKeyWindow || !NSApplication.shared.isActive)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(panel.frame == place)
        #expect(panel.alphaValue == 1)
        #expect(panel.contentView?.layer?.animation(forKey: "enter") == nil)
        state.menu = .plus(.slashCommands)
        await Self.settle()
        #expect(panel.alphaValue == 1)
        #expect(panel.contentView?.layer?.animation(forKey: "enter") == nil)
    }

    // MARK: - Submenu places

    private struct PlusContentHost: View {
        let hover: SubmenuHover<PlusMenuSide>

        var body: some View {
            PlusMenuContent(side: hover.side, commands: catalog.commands, actions: .init(), hover: hover)
                .frame(width: 600, height: 460, alignment: .bottomLeading)
        }
    }

    private struct PickerContentHost: View {
        let hover: SubmenuHover<ModelPickerSide>

        var body: some View {
            ModelPickerContent(items: ModelMenuItems(groups: [ModelGroup(engine: .claude, title: "Claude",
                                                                         current: catalog.current)],
                                                     current: "opus", engine: .claude, isLocked: false),
                               effort: "high", fastMode: false, fastUnavailableReason: nil, side: hover.side,
                               actions: .init(), hover: hover)
                .frame(width: 600, height: 460, alignment: .bottomTrailing)
        }
    }

    @Test func hoverKnowsWhereTheOpenSubmenuIs() async throws {
        let hover = SubmenuHover<PlusMenuSide>()
        let window = Self.window(PlusContentHost(hover: hover), width: 600, height: 460)
        defer { window.close() }
        await Self.settle()
        let menuHeight = Self.size(PlusMenuContent(side: nil, commands: [], actions: .init())).height
        for side in [PlusMenuSide.slashCommands, nil, .slashCommands] {
            hover.open(side)
            await Self.settle()
            guard side != nil else {
                #expect(hover.submenuFrame == nil)
                continue
            }
            let frame = try #require(hover.submenuFrame)
            #expect(frame.minX == 258)
            #expect(abs(frame.maxY - menuHeight) <= 1)
            #expect(frame.height > menuHeight)
        }
    }

    @Test func thePickersSubmenuIsPlacedToTheLeftOfItsMenu() async {
        let hover = SubmenuHover<ModelPickerSide>()
        let window = Self.window(PickerContentHost(hover: hover), width: 600, height: 460)
        defer { window.close() }
        await Self.settle()
        hover.open(.effort)
        await Self.settle()
        #expect(hover.submenuFrame?.minX == -206)
        #expect(hover.submenuFrame?.maxX == -6)
    }

    private struct FolderHost: View {
        @Bindable var state: MenuState
        let actions: FakeFolderActions
        var place = FolderMenuItems.Place.folder

        var body: some View {
            VStack {
                Spacer()
                HStack {
                    FolderMenu(menu: $state.menu,
                               items: FolderMenuItems(folder: URL(fileURLWithPath: "/work/Shuttle", isDirectory: true),
                                                      place: place, extraFolders: [], recentFolders: [],
                                                      isUnsent: true),
                               actions: actions, onChangeFolder: { _ in }, onAddFolder: { _ in },
                               onRemoveFolder: { _ in }, onNoFolder: {})
                    Spacer()
                }
            }
            .frame(width: 400, height: 300)
        }
    }

    @Test func optionCommandCCopiesThePath() async {
        let state = MenuState()
        let actions = FakeFolderActions()
        let window = Self.window(FolderHost(state: state, actions: actions), width: 400, height: 300)
        await Self.settle()
        let shortcut = Self.key("c", code: 8, flags: [.command, .option], window: window)
        #expect(window.performKeyEquivalent(with: shortcut))
        await Self.settle()
        #expect(actions.calls == [.copyPath(URL(fileURLWithPath: "/work/Shuttle", isDirectory: true))])
        window.close()
    }

    @Test func withoutAFolderThereIsNoPathToCopy() async throws {
        let state = MenuState()
        let actions = FakeFolderActions()
        let window = Self.window(FolderHost(state: state, actions: actions, place: .noFolder), width: 400, height: 300)
        defer { window.close() }
        await Self.settle()
        let shortcut = Self.key("c", code: 8, flags: [.command, .option], window: window)
        #expect(!window.performKeyEquivalent(with: shortcut))
        state.menu = .folder
        await Self.settle()
        #expect(try #require(window.childWindows?.first).performKeyEquivalent(with: shortcut) == false)
        await Self.settle()
        #expect(actions.calls.isEmpty)
    }

    // MARK: - Context

    private struct ContextHost: View {
        @Bindable var state: MenuState
        let usage: ContextUsage

        var body: some View {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    ContextMeter(menu: $state.menu, usage: usage)
                }
            }
            .frame(width: 680, height: 420)
        }
    }

    @Test func contextMenuIsAMenu() async throws {
        let state = MenuState()
        let window = Self.window(ContextHost(state: state, usage: ContextTestData.full))
        defer { window.close() }
        await Self.settle()
        state.menu = .context
        await Self.settle()
        let panel = try #require(window.childWindows?.first)
        #expect(panel.frame.width == 320)
        #expect(abs(panel.frame.maxX - window.frame.maxX) <= 1)
        #expect(MenuPanelController.handle(Self.key("\u{1b}", code: 53, window: window)) == true)
        #expect(state.menu == nil)
        await Self.settle()
        #expect(window.childWindows?.isEmpty ?? true)
    }

    @Test func openingAListKeepsTheMenuAboveItsChip() async throws {
        let state = MenuState()
        let window = Self.window(ContextHost(state: state, usage: ContextTestData.full))
        defer { window.close() }
        await Self.settle()
        state.menu = .context
        await Self.settle()
        let panel = try #require(window.childWindows?.first)
        let closed = panel.frame
        let memoryRow: CGFloat = 65
        await panel.click(at: NSPoint(x: 100, y: memoryRow + 24))
        await Self.settle()
        let open = panel.frame
        #expect(open.height > closed.height)
        #expect(open.minY == closed.minY)
        #expect(open.maxX == closed.maxX)
        await panel.click(at: NSPoint(x: 100, y: memoryRow))
        await Self.settle()
        #expect(panel.frame.height >= open.height)
        #expect(panel.frame.minY == closed.minY)
        #expect(panel.frame.maxY <= (window.screen?.visibleFrame.maxY ?? .infinity))
    }

    @Test func aMenuWithLittleRoomScrolls() {
        let popover = ContextPopover(usage: ContextTestData.full, openLists: ["mcp", "memory"])
        #expect(Self.size(popover.environment(\.menuRoom, 400)).height == 400)
        #expect(Self.size(popover).height > 600)
    }
}
