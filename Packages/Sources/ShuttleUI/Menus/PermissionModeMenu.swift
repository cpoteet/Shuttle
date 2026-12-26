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

nonisolated enum NoSubmenu: Hashable { case never }

/// The menu opens over a resting pointer, whose row Return must not pick: it counts once it has moved.
nonisolated struct PermissionModeKeys: Equatable {
    private var keys = MenuKeys<String, NoSubmenu>()
    private var hasPointerMoved = false

    var row: String? { keys.row }
    var highlightsPointer: Bool { hasPointerMoved && row == nil }

    mutating func pointerMoved() {
        keys = MenuKeys()
        hasPointerMoved = true
    }

    mutating func press(_ key: MenuKey, modes: [String],
                        pointer: MenuPlace<String, NoSubmenu>?) -> MenuKeys<String, NoSubmenu>.Result {
        keys.press(key, rows: modes.map { ($0, nil) }, openSide: nil,
                   pointer: hasPointerMoved ? pointer : nil) { _ in 0 }.result
    }
}

// See docs/notes/implementation-notes.md#composer-menus
public struct PermissionModeMenu: View {
    @Binding private var menu: ComposerMenu?
    private let items: PermissionModeItems
    private let onPickMode: (String) -> Void
    @State private var keys = PermissionModeKeys()
    @State private var pointer = MenuPointer<String, NoSubmenu>()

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
        .composerMenu(isPresented: isOpen, edge: .leading, onDismiss: { menu = nil }, onKey: key) {
            PermissionModeList(items: items, selection: keys.row, pointer: pointer,
                               highlightsPointer: keys.highlightsPointer, onPointerMove: { keys.pointerMoved() },
                               onPick: pick)
        }
        .onChange(of: isOpen) {
            keys = PermissionModeKeys()
            pointer.reset()
        }
    }

    private func key(_ press: MenuKeyPress) -> Bool {
        guard let key = press.menuKey else { return false }
        let result = keys.press(key, modes: items.modes.map(\.id), pointer: pointer.place)
        if case .pick(let id) = result { pick(id) }
        return result != .ignored
    }

    private func pick(_ id: String) {
        menu = nil
        onPickMode(id)
    }
}

struct PermissionModeList: View {
    let items: PermissionModeItems
    /// The keyboard's row; nil when the pointer picks.
    var selection: String?
    var pointer = MenuPointer<String, NoSubmenu>()
    var highlightsPointer = true
    var onPointerMove: () -> Void = {}
    let onPick: (String) -> Void
    @State private var hover = SubmenuHover<NoSubmenu>()

    var body: some View {
        MenuWithSubmenu(hover: hover, pointer: pointer, side: nil, submenuEdge: .trailing,
                        onPointerMove: onPointerMove) {
            ComposerMenuCard(width: 320) {
                ForEach(items.modes, id: \.id) { mode in
                    let isCurrent = mode.id == items.currentID
                    Button { onPick(mode.id) } label: { label(mode, isCurrent: isCurrent) }
                        .buttonStyle(MenuRowStyle(isHighlighted: mode.id == selection, isCurrent: isCurrent,
                                                  verticalPadding: 8))
                        .menuRow(mode.id, opens: nil, hover, pointer)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                }
            }
        } submenu: { _ in
            EmptyView()
        }
        .environment(\.menuHighlightsPointer, highlightsPointer)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Permission mode")
    }

    private func label(_ mode: PermissionModeOption, isCurrent: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(mode.name)
                    .fontWeight(.medium)
                Text(mode.summary)
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(isCurrent ? ActivityPalette.text : ShuttleTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if isCurrent {
                MenuCheck()
                    .padding(.top, 3)
            }
        }
    }
}
