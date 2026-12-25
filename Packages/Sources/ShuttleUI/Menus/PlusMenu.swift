import ShuttleCore
import SwiftUI

/// The engine's permission modes with the current one; none is current until a mode is reported.
public nonisolated struct PermissionModeItems: Sendable, Equatable {
    public let modes: [PermissionModeOption]
    public let currentID: String?
    private let reported: String?

    public init(modes: [PermissionModeOption], current: String?) {
        self.modes = modes
        let reported = current?.isEmpty ?? true ? nil : current
        self.reported = reported
        currentID = modes.first { $0.id == reported }?.id
    }

    public var currentName: String {
        modes.first { $0.id == currentID }?.name ?? reported ?? ""
    }
}

// MARK: - + menu

nonisolated enum PlusMenuItem: Hashable {
    case addFiles
    case addFolder
    case slashCommands
    case permissionModes

    static func rows(hasModes: Bool) -> [(row: PlusMenuItem, side: PlusMenuSide?)] {
        [(.addFiles, nil), (.addFolder, nil), (.slashCommands, .slashCommands)]
            + (hasModes ? [(.permissionModes, .permissionModes)] : [])
    }
}

public struct PlusMenu: View {
    @Binding private var menu: ComposerMenu?
    private let modes: PermissionModeItems
    private let commands: [SlashCommand]
    private let onAddFiles: () -> Void
    private let onAddFolder: () -> Void
    private let onPickCommand: (SlashCommand) -> Void
    private let onPickMode: (String) -> Void
    @State private var reach = EdgeInsets()
    @State private var hover = SubmenuHover<PlusMenuSide>()
    @State private var keys = MenuKeys<PlusMenuItem, PlusMenuSide>()
    @State private var pointer = MenuPointer<PlusMenuItem, PlusMenuSide>()
    @State private var tab = SlashTab.all

    /// Each pick closes the menu, then runs its closure; the two Add closures open their own panels.
    public init(menu: Binding<ComposerMenu?>, modes: [PermissionModeOption], permissionMode: String?,
                commands: [SlashCommand], onAddFiles: @escaping () -> Void, onAddFolder: @escaping () -> Void,
                onPickCommand: @escaping (SlashCommand) -> Void, onPickMode: @escaping (String) -> Void) {
        _menu = menu
        self.modes = PermissionModeItems(modes: modes, current: permissionMode)
        self.commands = commands
        self.onAddFiles = onAddFiles
        self.onAddFolder = onAddFolder
        self.onPickCommand = onPickCommand
        self.onPickMode = onPickMode
    }

    public var body: some View {
        let isOpen = menu?.isPlus ?? false
        ComposerPlusButton(isOpen: isOpen) { menu = isOpen ? nil : .plus() }
            .help("Add files, folders or commands")
            .onGeometryChange(for: EdgeInsets.self) { proxy in
                Self.reachToBox(proxy.frame(in: .named(ComposerLook.boxSpace)))
            } action: { reach = $0 }
            .composerMenu(isPresented: isOpen, edge: .leading, gap: 6, reach: reach, onDismiss: { menu = nil },
                          onKey: key) {
                PlusMenuContent(side: menu?.plusSide, modes: modes, commands: commands, tab: tab, actions: actions,
                                hover: hover, keys: keys, pointer: pointer, onPointerMove: { keys = MenuKeys() })
            }
            .onChange(of: menu, initial: true) { follow() }
            .onChange(of: hover.side) {
                if let menu, menu.isPlus, menu.plusSide != hover.side { self.menu = .plus(hover.side) }
            }
    }

    private func follow() {
        guard let menu, menu.isPlus else {
            hover.reset()
            pointer.reset()
            keys = MenuKeys()
            tab = .all
            return
        }
        guard hover.side != menu.plusSide else { return }
        hover.open(menu.plusSide)
        if let side = menu.plusSide { keys.enter(side, rows: rows) }
    }

    private var rows: [(row: PlusMenuItem, side: PlusMenuSide?)] {
        PlusMenuItem.rows(hasModes: !modes.modes.isEmpty)
    }

    private func key(_ press: MenuKeyPress) -> Bool {
        guard let key = press.menuKey else { return false }
        let shown = SlashTabs(commands, selected: tab).shown
        let (result, side) = keys.press(key, rows: rows, openSide: hover.side, pointer: pointer.place) { side in
            switch side {
            case .slashCommands: shown.count
            case .permissionModes: modes.modes.count
            }
        }
        guard result != .ignored else { return false }
        hover.open(side)
        switch result {
        case .pick(.addFiles): actions.addFiles()
        case .pick(.addFolder): actions.addFolder()
        case .pickInSubmenu(.slashCommands, let index): actions.pickCommand(shown[index])
        case .pickInSubmenu(.permissionModes, let index): actions.pickMode(modes.modes[index].id)
        case .pick(.slashCommands), .pick(.permissionModes), .used, .ignored: break
        }
        return true
    }

    /// The mockup opens the menu above the whole message box, flush with its leading edge.
    nonisolated static func reachToBox(_ frame: CGRect) -> EdgeInsets {
        guard (0...24).contains(frame.minX), (0...400).contains(frame.minY) else { return EdgeInsets() }
        return EdgeInsets(top: frame.minY, leading: frame.minX, bottom: 0, trailing: 0)
    }

    private var actions: PlusMenuContent.Actions {
        PlusMenuContent.Actions(
            addFiles: { close(then: onAddFiles) },
            addFolder: { close(then: onAddFolder) },
            open: { hover.open($0) },
            pickTab: show,
            pickCommand: { command in close { onPickCommand(command) } },
            pickMode: { id in close { onPickMode(id) } })
    }

    private func show(_ tab: SlashTab) {
        self.tab = tab
        keys = MenuKeys()
        keys.enter(.slashCommands, rows: rows)
        pointer.forgetRow(of: .slashCommands)
    }

    private func close(then action: () -> Void) {
        menu = nil
        action()
    }
}

struct PlusMenuContent: View {
    struct Actions {
        var addFiles: () -> Void = {}
        var addFolder: () -> Void = {}
        var open: (PlusMenuSide) -> Void = { _ in }
        var pickTab: (SlashTab) -> Void = { _ in }
        var pickCommand: (SlashCommand) -> Void = { _ in }
        var pickMode: (String) -> Void = { _ in }
    }

    let side: PlusMenuSide?
    let modes: PermissionModeItems
    let commands: [SlashCommand]
    var tab = SlashTab.all
    let actions: Actions
    var hover = SubmenuHover<PlusMenuSide>()
    var keys = MenuKeys<PlusMenuItem, PlusMenuSide>()
    var pointer = MenuPointer<PlusMenuItem, PlusMenuSide>()
    var onPointerMove: () -> Void = {}

    var body: some View {
        MenuWithSubmenu(hover: hover, pointer: pointer, side: side, submenuEdge: .trailing,
                        onPointerMove: onPointerMove) {
            ComposerMenuCard(width: 252) {
                Button(action: actions.addFiles) {
                    PlusMenuRow(title: "Add files or photos", systemImage: "paperclip") {
                        MenuTrailingText(text: "⌘U")
                    }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: keys.row == .addFiles))
                .menuRow(.addFiles, opens: nil, hover, pointer)
                Button(action: actions.addFolder) {
                    PlusMenuRow(title: "Add folder", systemImage: "folder") { EmptyView() }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: keys.row == .addFolder))
                .menuRow(.addFolder, opens: nil, hover, pointer)
                Button { actions.open(.slashCommands) } label: {
                    PlusMenuRow(title: "Slash commands") {
                        Text(verbatim: "/")
                            .font(.system(size: TypeSize.body, weight: .medium))
                    } trailing: {
                        EmptyView()
                    }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: side == .slashCommands || keys.row == .slashCommands))
                .menuRow(.slashCommands, opens: .slashCommands, hover, pointer)
                if !modes.modes.isEmpty {
                    MenuDivider()
                    Button { actions.open(.permissionModes) } label: {
                        PlusMenuRow(title: "Permission mode", systemImage: "shield") {
                            MenuTrailingText(text: modes.currentName)
                            MenuChevron()
                        }
                    }
                    .buttonStyle(MenuRowStyle(isHighlighted: side == .permissionModes || keys.row == .permissionModes))
                    .menuRow(.permissionModes, opens: .permissionModes, hover, pointer)
                    .accessibilityValue(modes.currentName)
                }
            }
        } submenu: { side in
            switch side {
            case .permissionModes:
                ComposerMenuCard(width: 320) {
                    PermissionModeList(items: modes, selection: keys.submenuRow,
                                       onHover: { pointer.hover($1, at: $0, of: side) }, onPick: actions.pickMode)
                }
            case .slashCommands:
                ComposerMenuCard(width: nil, padding: 0) {
                    SlashCommandList(tabs: SlashTabs(commands, selected: tab), selection: keys.submenuRow,
                                     onTab: actions.pickTab,
                                     onHover: { pointer.hover($1, at: $0, of: side) }, onPick: actions.pickCommand)
                }
            }
        }
        .environment(\.menuHighlightsPointer, keys.row == nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add")
    }
}

private struct PlusMenuRow<Icon: View, Trailing: View>: View {
    let title: String
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 8)
            trailing
        }
    }
}

private struct PlusMenuSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.symbol(13))
    }
}

extension PlusMenuRow where Icon == PlusMenuSymbol {
    init(title: String, systemImage: String, @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, icon: { PlusMenuSymbol(name: systemImage) }, trailing: trailing)
    }
}

// MARK: - Modes

struct PermissionModeList: View {
    let items: PermissionModeItems
    /// The keyboard's row; nil when the pointer picks.
    var selection: Int?
    var onHover: (Int, Bool) -> Void = { _, _ in }
    let onPick: (String) -> Void

    var body: some View {
        ForEach(Array(items.modes.enumerated()), id: \.element.id) { index, mode in
            let isCurrent = mode.id == items.currentID
            Button { onPick(mode.id) } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.name)
                            .fontWeight(.medium)
                        Text(mode.summary)
                            .font(.system(size: TypeSize.small))
                            .foregroundStyle(ShuttleTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if isCurrent {
                        MenuCheck()
                            .padding(.top, 3)
                    }
                }
            }
            .buttonStyle(MenuRowStyle(isHighlighted: index == selection, verticalPadding: 8))
            .onHover { onHover(index, $0) }
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
    }
}

public struct PermissionModeMenu: View {
    @Binding private var menu: ComposerMenu?
    private let items: PermissionModeItems
    private let onPickMode: (String) -> Void

    public init(menu: Binding<ComposerMenu?>, modes: [PermissionModeOption], permissionMode: String?,
                onPickMode: @escaping (String) -> Void) {
        _menu = menu
        items = PermissionModeItems(modes: modes, current: permissionMode)
        self.onPickMode = onPickMode
    }

    public var body: some View {
        let isOpen = menu == .permissionModes
        Button { menu = isOpen ? nil : .permissionModes } label: {
            ComposerChipLabel(items.currentName, systemImage: "shield", tone: .secondary)
        }
        .buttonStyle(ComposerChipButtonStyle(isOpen: isOpen))
        .help("Permission mode")
        .accessibilityLabel("Permission mode")
        .accessibilityValue(items.currentName)
        .composerMenu(isPresented: isOpen, edge: .leading, onDismiss: { menu = nil }) {
            ComposerMenuCard(width: 320) {
                PermissionModeList(items: items) { id in
                    menu = nil
                    onPickMode(id)
                }
            }
        }
    }
}
