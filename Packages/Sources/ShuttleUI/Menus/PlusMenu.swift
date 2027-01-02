import ShuttleCore
import SwiftUI

nonisolated enum PlusMenuItem: Hashable {
    case addFiles
    case addFolder
    case toolServers
    case macApps
    case slashCommands

    static func rows(_ macApps: MacAppsChoice?) -> [(row: PlusMenuItem, side: PlusMenuSide?)] {
        [(.addFiles, nil), (.addFolder, nil), (.toolServers, .toolServers)]
            + (macApps?.canToggle == true ? [(.macApps, nil)] : []) + [(.slashCommands, .slashCommands)]
    }
}

public struct PlusMenu: View {
    @Binding private var menu: ComposerMenu?
    private let commands: [SlashCommand]
    private let onAddFiles: () -> Void
    private let onAddFolder: () -> Void
    private let onPickCommand: (SlashCommand) -> Void
    @State private var reach = EdgeInsets()
    @State private var hover = SubmenuHover<PlusMenuSide>()
    @State private var keys = MenuKeys<PlusMenuItem, PlusMenuSide>()
    @State private var pointer = MenuPointer<PlusMenuItem, PlusMenuSide>()
    @State private var tab = SlashTab.all
    private let toolServers: ToolServersSource?
    @State private var servers = ToolServersState()
    @State private var macApps = MacAppsState()

    /// Each pick closes the menu, then runs its closure; the two Add closures open their own panels.
    /// Without `toolServers` their submenu stays empty.
    public init(menu: Binding<ComposerMenu?>, commands: [SlashCommand], toolServers: ToolServersSource? = nil,
                onAddFiles: @escaping () -> Void,
                onAddFolder: @escaping () -> Void, onPickCommand: @escaping (SlashCommand) -> Void) {
        _menu = menu
        self.commands = commands
        self.toolServers = toolServers
        self.onAddFiles = onAddFiles
        self.onAddFolder = onAddFolder
        self.onPickCommand = onPickCommand
    }

    public var body: some View {
        let isOpen = menu?.isPlus ?? false
        ComposerPlusButton(isOpen: isOpen) { menu = isOpen ? nil : .plus() }
            .help("Add files, folders or commands, or choose MCP servers")
            .onGeometryChange(for: EdgeInsets.self) { proxy in
                Self.reachToBox(proxy.frame(in: .named(ComposerLook.boxSpace)))
            } action: { reach = $0 }
            .composerMenu(isPresented: isOpen, edge: .leading, gap: 6, reach: reach, onDismiss: { menu = nil },
                          onKey: key) {
                PlusMenuContent(side: menu?.plusSide, commands: commands, tab: tab, toolServers: toolServers,
                                servers: servers, macApps: macApps.choice(of: toolServers), actions: actions, hover: hover, keys: keys, pointer: pointer,
                                onPointerMove: { keys = MenuKeys() })
                    .task { await macApps.read(toolServers) }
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
            servers.reset()
            return
        }
        guard hover.side != menu.plusSide else { return }
        hover.open(menu.plusSide)
        if let side = menu.plusSide { keys.enter(side, rows: rows) }
    }

    private func key(_ press: MenuKeyPress) -> Bool {
        let isOnServer = hover.side == .toolServers && keys.submenuRow != nil
        let isOnSwitch = isOnServer || keys.row == .macApps
        guard let key = press.menuKey ?? (press.isSpace && isOnSwitch ? .confirm : nil) else { return false }
        let shown = SlashTabs(commands, selected: tab).shown
        let (result, side) = keys.press(key, rows: rows, openSide: hover.side,
                                        pointer: pointer.place) { side in
            side == .toolServers ? serverRows.count : shown.count
        }
        guard result != .ignored else { return false }
        hover.open(side)
        switch result {
        case .pick(.addFiles): actions.addFiles()
        case .pick(.addFolder): actions.addFolder()
        case .pick(.macApps): actions.toggleMacApps()
        case .pickInSubmenu(.toolServers, let index):
            if let toolServers, serverRows.indices.contains(index) { servers.toggle(serverRows[index], of: toolServers) }
        case .pickInSubmenu(.slashCommands, let index): actions.pickCommand(shown[index])
        case .pick(.slashCommands), .pick(.toolServers), .used, .ignored: break
        }
        return true
    }

    private var rows: [(row: PlusMenuItem, side: PlusMenuSide?)] { PlusMenuItem.rows(macApps.choice(of: toolServers)) }

    private var serverRows: [ToolServerRow] {
        toolServers.map { servers.sections(of: $0).flatMap(\.rows) } ?? []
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
            toggleMacApps: { macApps.toggle(toolServers) },
            open: { hover.open($0) },
            pickTab: show,
            pickCommand: { command in close { onPickCommand(command) } })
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
        var toggleMacApps: () -> Void = {}
        var open: (PlusMenuSide) -> Void = { _ in }
        var pickTab: (SlashTab) -> Void = { _ in }
        var pickCommand: (SlashCommand) -> Void = { _ in }
    }

    let side: PlusMenuSide?
    let commands: [SlashCommand]
    var tab = SlashTab.all
    var toolServers: ToolServersSource?
    var servers = ToolServersState()
    var macApps: MacAppsChoice?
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
                    PlusMenuRow(title: "Add files or photos", systemImage: "paperclip") { EmptyView() }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: keys.row == .addFiles))
                .menuRow(.addFiles, opens: nil, hover, pointer)
                Button(action: actions.addFolder) {
                    PlusMenuRow(title: "Add folder", systemImage: "folder") { EmptyView() }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: keys.row == .addFolder))
                .menuRow(.addFolder, opens: nil, hover, pointer)
                Button { actions.open(.toolServers) } label: {
                    PlusMenuRow(title: "MCP servers", systemImage: "powerplug") { MenuChevron() }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: side == .toolServers || keys.row == .toolServers))
                .menuRow(.toolServers, opens: .toolServers, hover, pointer)
                if let macApps {
                    MacAppsRow(choice: macApps, isSelected: keys.row == .macApps, action: actions.toggleMacApps)
                        .menuRow(.macApps, opens: nil, hover, pointer)
                }
                Button { actions.open(.slashCommands) } label: {
                    PlusMenuRow(title: "Slash commands") {
                        Text(verbatim: "/")
                            .font(.system(size: TypeSize.body, weight: .medium))
                    } trailing: {
                        MenuChevron()
                    }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: side == .slashCommands || keys.row == .slashCommands))
                .menuRow(.slashCommands, opens: .slashCommands, hover, pointer)
            }
        } submenu: { side in
            switch side {
            case .toolServers:
                ComposerMenuCard(width: nil, padding: 0) {
                    if let toolServers {
                        ToolServersList(source: toolServers, state: servers, selection: keys.submenuRow,
                                        onHover: { pointer.hover($1, at: $0, of: side) })
                    }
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
