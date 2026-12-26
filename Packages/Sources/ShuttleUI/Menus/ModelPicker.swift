import ShuttleCore
import SwiftUI

public struct ModelPicker: View {
    @Binding private var menu: ComposerMenu?
    private let items: ModelMenuItems
    private let effort: String?
    private let fastMode: Bool?
    private let fastUnavailableReason: String?
    private let onPickModel: (ModelMenuItems.Row) -> Void
    private let onPickEffort: (String) -> Void
    private let onSetFast: (Bool) -> Void
    @State private var hover = SubmenuHover<ModelPickerSide>()
    @State private var keys = MenuKeys<ModelPickerItem, ModelPickerSide>()
    @State private var pointer = MenuPointer<ModelPickerItem, ModelPickerSide>()

    /// A model or effort pick closes the picker before its closure runs; the Fast switch leaves it open.
    public init(menu: Binding<ComposerMenu?>, items: ModelMenuItems, effort: String?, fastMode: Bool?,
                fastUnavailableReason: String?, onPickModel: @escaping (ModelMenuItems.Row) -> Void,
                onPickEffort: @escaping (String) -> Void, onSetFast: @escaping (Bool) -> Void) {
        _menu = menu
        self.items = items
        self.effort = effort
        self.fastMode = fastMode
        self.fastUnavailableReason = fastUnavailableReason
        self.onPickModel = onPickModel
        self.onPickEffort = onPickEffort
        self.onSetFast = onSetFast
    }

    public var body: some View {
        let isOpen = menu == .model
        let title = items.chipTitle(effort: effort, fastMode: fastMode)
        Button { menu = isOpen ? nil : .model } label: {
            ComposerChipLabel(title, showsChevron: true, tone: .primary)
        }
        .buttonStyle(ComposerChipButtonStyle(isOpen: isOpen))
        .help("Model")
        .accessibilityLabel("Model")
        .accessibilityValue(title)
        .composerMenu(isPresented: isOpen, edge: .trailing, onDismiss: close, onKey: key) {
            ModelPickerContent(items: items, effort: effort, fastMode: fastMode,
                               fastUnavailableReason: fastUnavailableReason, side: hover.side, actions: actions,
                               hover: hover, keys: keys, pointer: pointer, onPointerMove: { keys = MenuKeys() })
        }
        .onChange(of: isOpen) {
            hover.reset()
            pointer.reset()
            keys = MenuKeys()
        }
    }

    private var actions: ModelPickerContent.Actions {
        ModelPickerContent.Actions(
            pickModel: pick,
            pickEffort: { level in
                close()
                onPickEffort(level)
            },
            open: { hover.open($0) },
            setFast: onSetFast)
    }

    private func key(_ press: MenuKeyPress) -> Bool {
        if let digit = press.digit {
            guard let row = items.row(forKey: digit) else { return false }
            pick(row)
            return true
        }
        guard let key = press.menuKey else { return false }
        let levels = items.currentModel?.effortLevels ?? []
        let rows = ModelPickerItem.rows(items, fastUnavailableReason: fastUnavailableReason)
        let (result, side) = keys.press(key, rows: rows, openSide: hover.side, pointer: pointer.place) { side in
            switch side {
            case .effort: levels.count
            case .more: items.more.count
            }
        }
        guard result != .ignored else { return false }
        hover.open(side)
        switch result {
        case .pick(.model(let id)): items.rows.first { $0.id == id }.map(pick)
        case .pick(.fast): onSetFast(fastMode != true)
        case .pickInSubmenu(.effort, let index): actions.pickEffort(levels[index])
        case .pickInSubmenu(.more, let index): pick(items.more[index])
        case .pick(.effort), .pick(.more), .used, .ignored: break
        }
        return true
    }

    private func pick(_ row: ModelMenuItems.Row) {
        close()
        onPickModel(row)
    }

    private func close() {
        menu = nil
    }
}

nonisolated enum ModelPickerSide: Hashable {
    case effort
    case more
}

nonisolated enum ModelPickerItem: Hashable {
    case model(ModelMenuItems.Row.ID)
    case effort
    case more
    case fast

    static func rows(_ items: ModelMenuItems,
                     fastUnavailableReason: String?) -> [(row: ModelPickerItem, side: ModelPickerSide?)] {
        var rows: [(row: ModelPickerItem, side: ModelPickerSide?)] = items.rows.map { (.model($0.id), nil) }
        if items.currentModel?.effortLevels.isEmpty == false { rows.append((.effort, .effort)) }
        if !items.more.isEmpty { rows.append((.more, .more)) }
        if items.currentModel?.supportsFast == true, fastUnavailableReason?.isEmpty ?? true {
            rows.append((.fast, nil))
        }
        return rows
    }
}

struct ModelPickerContent: View {
    struct Actions {
        var pickModel: (ModelMenuItems.Row) -> Void = { _ in }
        var pickEffort: (String) -> Void = { _ in }
        var open: (ModelPickerSide) -> Void = { _ in }
        var setFast: (Bool) -> Void = { _ in }
    }

    let items: ModelMenuItems
    let effort: String?
    let fastMode: Bool?
    let fastUnavailableReason: String?
    let side: ModelPickerSide?
    let actions: Actions
    var hover = SubmenuHover<ModelPickerSide>()
    var keys = MenuKeys<ModelPickerItem, ModelPickerSide>()
    var pointer = MenuPointer<ModelPickerItem, ModelPickerSide>()
    var onPointerMove: () -> Void = {}

    private var levels: [String] { items.currentModel?.effortLevels ?? [] }

    var body: some View {
        MenuWithSubmenu(hover: hover, pointer: pointer, side: side == .effort && levels.isEmpty ? nil : side,
                        submenuEdge: .leading, onPointerMove: onPointerMove) {
            ComposerMenuCard(width: 268) { main }
        } submenu: { side in
            switch side {
            case .effort:
                ComposerMenuCard(width: 200) { effortList }
            case .more:
                ComposerMenuCard(width: 268) { moreList }
            }
        }
        .environment(\.menuHighlightsPointer, keys.row == nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Model")
    }

    @ViewBuilder private var main: some View {
        ForEach(Array(items.sections.enumerated()), id: \.element.id) { index, section in
            MenuTitle(title: section.title, top: index == 0 ? 6 : 10)
            ForEach(section.rows) { row in
                Button { actions.pickModel(row) } label: { ModelRowLabel(row: row) }
                    .buttonStyle(MenuRowStyle(isHighlighted: keys.row == .model(row.id), isCurrent: row.isCurrent))
                    .menuRow(.model(row.id), opens: nil, hover, pointer)
                    .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
            }
        }
        MenuDivider()
        if !levels.isEmpty {
            Button { actions.open(.effort) } label: {
                HStack(spacing: 10) {
                    Text("Effort")
                    Spacer(minLength: 8)
                    if let effort, !effort.isEmpty {
                        MenuTrailingText(text: ModelMenuItems.levelName(effort))
                    }
                    MenuChevron()
                }
            }
            .buttonStyle(MenuRowStyle(isHighlighted: side == .effort || keys.row == .effort))
            .menuRow(.effort, opens: .effort, hover, pointer)
        }
        Button { actions.open(.more) } label: {
            HStack(spacing: 10) {
                Text("More models")
                Spacer(minLength: 8)
                MenuChevron()
            }
        }
        .buttonStyle(MenuRowStyle(isHighlighted: side == .more || keys.row == .more))
        .disabled(items.more.isEmpty)
        .menuRow(.more, opens: items.more.isEmpty ? nil : .more, hover, pointer)
        if items.currentModel?.supportsFast == true {
            MenuDivider()
            FastModeRow(isOn: fastMode == true, unavailableReason: fastUnavailableReason,
                        isHighlighted: keys.row == .fast, setFast: actions.setFast)
                .menuRow(.fast, opens: nil, hover, pointer)
        }
    }

    @ViewBuilder private var effortList: some View {
        MenuTitle(title: "Effort")
        ForEach(Array(levels.enumerated()), id: \.element) { index, level in
            let isCurrent = level == effort
            Button { actions.pickEffort(level) } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text(ModelMenuItems.levelName(level))
                        if level == items.currentModel?.defaultEffort { DefaultTag(isCurrent: isCurrent) }
                    }
                    Spacer(minLength: 8)
                    if isCurrent { MenuCheck() }
                }
            }
            .buttonStyle(MenuRowStyle(isHighlighted: index == keys.submenuRow, isCurrent: isCurrent))
            .onHover { pointer.hover($0, at: index, of: .effort) }
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
    }

    @ViewBuilder private var moreList: some View {
        MenuTitle(title: "More models")
        ForEach(Array(items.more.enumerated()), id: \.element.id) { index, row in
            Button { actions.pickModel(row) } label: {
                HStack(spacing: 10) {
                    Text(row.model.displayName)
                    Spacer(minLength: 8)
                    if row.isCurrent { MenuCheck() }
                }
            }
            .buttonStyle(MenuRowStyle(isHighlighted: index == keys.submenuRow, isCurrent: row.isCurrent))
            .onHover { pointer.hover($0, at: index, of: .more) }
            .help(row.model.summary ?? row.model.displayName)
            .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
        }
    }
}

private struct DefaultTag: View {
    let isCurrent: Bool

    var body: some View {
        Text("Default")
            .font(.system(size: TypeSize.small))
            .foregroundStyle(isCurrent ? ActivityPalette.text : ShuttleTheme.secondaryText)
            .lineLimit(1)
            .fixedSize()
    }
}

private struct ModelRowLabel: View {
    let row: ModelMenuItems.Row

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(row.model.displayName)
                if row.model.isRecommended { DefaultTag(isCurrent: row.isCurrent) }
            }
            Spacer(minLength: 8)
            if row.isCurrent { MenuCheck() }
            Text(row.key.map(String.init) ?? "")
                .font(.key)
                .foregroundStyle(row.isCurrent ? ActivityPalette.text : ShuttleTheme.secondaryText)
                .frame(width: 14, alignment: .trailing)
                .accessibilityLabel(row.key.map { "Key \($0)" } ?? "")
        }
        .help(row.model.summary ?? row.model.displayName)
    }
}

private struct FastModeRow: View {
    let isOn: Bool
    let unavailableReason: String?
    let isHighlighted: Bool
    let setFast: (Bool) -> Void

    private var reason: String? {
        guard let unavailableReason, !unavailableReason.isEmpty else { return nil }
        return unavailableReason
    }

    var body: some View {
        Button { setFast(!isOn) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Fast mode")
                    Text(reason ?? "Faster output, same model")
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                SwitchTrack(isOn: isOn && reason == nil)
            }
        }
        .buttonStyle(MenuRowStyle(isHighlighted: isHighlighted))
        .disabled(reason != nil)
        .accessibilityLabel("Fast mode")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct SwitchTrack: View {
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(isOn ? ShuttleTheme.accent : ActivityPalette.switchedOff)
            .frame(width: 30, height: 18)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? ActivityPalette.onAccent : .white)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    .frame(width: 14, height: 14)
                    .padding(2)
            }
            .animation(Motion.quick.move(reduceMotion: reduceMotion), value: isOn)
            .accessibilityHidden(true)
    }
}
