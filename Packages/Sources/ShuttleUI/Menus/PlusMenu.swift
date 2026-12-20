import ShuttleCore
import SwiftUI

/// The engine's permission modes with the current one; with no mode reported, the first (the engine's default).
public nonisolated struct PermissionModeItems: Sendable, Equatable {
    public let modes: [PermissionModeOption]
    public let currentID: String?
    private let reported: String?

    public init(modes: [PermissionModeOption], current: String?) {
        self.modes = modes
        let reported = current?.isEmpty ?? true ? nil : current
        self.reported = reported
        if let reported {
            currentID = modes.first { $0.id == reported }?.id
        } else {
            currentID = modes.first?.id
        }
    }

    public var currentName: String {
        modes.first { $0.id == currentID }?.name ?? reported ?? ""
    }
}

// MARK: - + menu

public struct PlusMenu: View {
    @Binding private var menu: ComposerMenu?
    private let modes: PermissionModeItems
    private let commands: [SlashCommand]
    private let onAddFiles: () -> Void
    private let onAddFolder: () -> Void
    private let onPickCommand: (SlashCommand) -> Void
    private let onPickMode: (String) -> Void
    @State private var reach = EdgeInsets()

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
            .composerMenu(isPresented: isOpen, edge: .leading, gap: 6, reach: reach, onDismiss: { menu = nil }) {
                PlusMenuContent(side: menu?.plusSide, modes: modes, commands: commands, actions: actions)
            }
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
            toggle: { side in menu = .plus(menu?.plusSide == side ? nil : side) },
            pickCommand: { command in close { onPickCommand(command) } },
            pickMode: { id in close { onPickMode(id) } })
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
        var toggle: (PlusMenuSide) -> Void = { _ in }
        var pickCommand: (SlashCommand) -> Void = { _ in }
        var pickMode: (String) -> Void = { _ in }
    }

    let side: PlusMenuSide?
    let modes: PermissionModeItems
    let commands: [SlashCommand]
    let actions: Actions

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ComposerMenuCard(width: 252) {
                Button(action: actions.addFiles) {
                    PlusMenuRow(title: "Add files or photos", systemImage: "paperclip") {
                        MenuTrailingText(text: "⌘U")
                    }
                }
                .buttonStyle(MenuRowStyle())
                Button(action: actions.addFolder) {
                    PlusMenuRow(title: "Add folder", systemImage: "folder") { EmptyView() }
                }
                .buttonStyle(MenuRowStyle())
                Button { actions.toggle(.slashCommands) } label: {
                    PlusMenuRow(title: "Slash commands", systemImage: "square.slash") { EmptyView() }
                }
                .buttonStyle(MenuRowStyle(isHighlighted: side == .slashCommands))
                if !modes.modes.isEmpty {
                    MenuDivider()
                    Button { actions.toggle(.permissionModes) } label: {
                        PlusMenuRow(title: "Permission mode", systemImage: "shield") {
                            MenuTrailingText(text: modes.currentName)
                            MenuChevron()
                        }
                    }
                    .buttonStyle(MenuRowStyle(isHighlighted: side == .permissionModes))
                    .accessibilityValue(modes.currentName)
                }
            }
            switch side {
            case .permissionModes:
                ComposerMenuCard(width: 320) {
                    PermissionModeList(items: modes, onPick: actions.pickMode)
                }
            case .slashCommands:
                ComposerMenuCard(width: nil, padding: 0) {
                    SlashCommandList(commands: commands, onPick: actions.pickCommand)
                }
            case nil:
                EmptyView()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Add")
    }
}

private struct PlusMenuRow<Trailing: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 8)
            trailing
        }
    }
}

// MARK: - Modes

struct PermissionModeList: View {
    let items: PermissionModeItems
    let onPick: (String) -> Void

    var body: some View {
        ForEach(items.modes, id: \.id) { mode in
            let isCurrent = mode.id == items.currentID
            Button { onPick(mode.id) } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(mode.name)
                            .fontWeight(.medium)
                        Text(mode.summary)
                            .font(.system(size: 12))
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
            .buttonStyle(MenuRowStyle(verticalPadding: 8))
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
