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
    @State private var side: ModelPickerSide?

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
                               fastUnavailableReason: fastUnavailableReason, side: side, actions: actions)
        }
        .onChange(of: isOpen) { side = nil }
    }

    private var actions: ModelPickerContent.Actions {
        ModelPickerContent.Actions(
            pickModel: pick,
            pickEffort: { level in
                close()
                onPickEffort(level)
            },
            toggle: { side = side == $0 ? nil : $0 },
            setFast: onSetFast)
    }

    private func key(_ press: MenuKeyPress) -> Bool {
        guard let digit = press.digit, let row = items.row(forKey: digit) else { return false }
        pick(row)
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

enum ModelPickerSide: Hashable {
    case effort
    case more
}

struct ModelPickerContent: View {
    struct Actions {
        var pickModel: (ModelMenuItems.Row) -> Void = { _ in }
        var pickEffort: (String) -> Void = { _ in }
        var toggle: (ModelPickerSide) -> Void = { _ in }
        var setFast: (Bool) -> Void = { _ in }
    }

    let items: ModelMenuItems
    let effort: String?
    let fastMode: Bool?
    let fastUnavailableReason: String?
    let side: ModelPickerSide?
    let actions: Actions

    private var levels: [String] { items.currentModel?.effortLevels ?? [] }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            switch side {
            case .effort where !levels.isEmpty:
                ComposerMenuCard(width: 200) { effortList }
            case .more:
                ComposerMenuCard(width: 268) { moreList }
            default:
                EmptyView()
            }
            ComposerMenuCard(width: 268) { main }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Model")
    }

    @ViewBuilder private var main: some View {
        ForEach(Array(items.sections.enumerated()), id: \.element.id) { index, section in
            MenuSectionHeader(title: section.title, top: index == 0 ? 6 : 8)
            ForEach(section.rows) { row in
                Button { actions.pickModel(row) } label: { ModelRowLabel(row: row) }
                    .buttonStyle(MenuRowStyle())
                    .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
            }
        }
        MenuDivider()
        if !levels.isEmpty {
            Button { actions.toggle(.effort) } label: {
                HStack(spacing: 10) {
                    Text("Effort")
                    Spacer(minLength: 8)
                    if let effort, !effort.isEmpty {
                        MenuTrailingText(text: ModelMenuItems.levelName(effort))
                    }
                    MenuChevron()
                }
            }
            .buttonStyle(MenuRowStyle(isHighlighted: side == .effort))
        }
        Button { actions.toggle(.more) } label: {
            HStack(spacing: 10) {
                Text("More models")
                Spacer(minLength: 8)
                MenuChevron()
            }
        }
        .buttonStyle(MenuRowStyle(isHighlighted: side == .more))
        .disabled(items.more.isEmpty)
        if items.currentModel?.supportsFast == true {
            MenuDivider()
            FastModeRow(isOn: fastMode == true, unavailableReason: fastUnavailableReason, setFast: actions.setFast)
        }
    }

    @ViewBuilder private var effortList: some View {
        MenuSectionHeader(title: "Effort")
        ForEach(levels, id: \.self) { level in
            let isCurrent = level == effort
            Button { actions.pickEffort(level) } label: {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text(ModelMenuItems.levelName(level))
                        if level == items.currentModel?.defaultEffort { DefaultTag() }
                    }
                    Spacer(minLength: 8)
                    if isCurrent { MenuCheck() }
                }
            }
            .buttonStyle(MenuRowStyle())
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
    }

    @ViewBuilder private var moreList: some View {
        MenuSectionHeader(title: "More models")
        ForEach(items.more) { row in
            Button { actions.pickModel(row) } label: {
                HStack(spacing: 10) {
                    Text(row.model.displayName)
                    Spacer(minLength: 8)
                    if row.isCurrent { MenuCheck() }
                }
            }
            .buttonStyle(MenuRowStyle())
            .help(row.model.summary ?? row.model.displayName)
            .accessibilityAddTraits(row.isCurrent ? .isSelected : [])
        }
    }
}

private struct DefaultTag: View {
    var body: some View {
        Text("Default")
            .font(.system(size: 11))
            .foregroundStyle(ShuttleTheme.secondaryText)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct ModelRowLabel: View {
    let row: ModelMenuItems.Row

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(row.model.displayName)
                if row.model.isRecommended { DefaultTag() }
            }
            Spacer(minLength: 8)
            if row.isCurrent { MenuCheck() }
            Text(row.key.map(String.init) ?? "")
                .font(.system(size: 12))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .frame(width: 14, alignment: .trailing)
                .accessibilityLabel(row.key.map { "Key \($0)" } ?? "")
        }
        .help(row.model.summary ?? row.model.displayName)
    }
}

private struct FastModeRow: View {
    let isOn: Bool
    let unavailableReason: String?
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
                        .font(.system(size: 12))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                SwitchTrack(isOn: isOn && reason == nil)
            }
        }
        .buttonStyle(MenuRowStyle())
        .disabled(reason != nil)
        .accessibilityLabel("Fast mode")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

private struct SwitchTrack: View {
    let isOn: Bool

    var body: some View {
        Capsule()
            .fill(isOn ? ShuttleTheme.accent : Color.primary.opacity(0.18))
            .frame(width: 30, height: 18)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                    .frame(width: 14, height: 14)
                    .padding(2)
            }
            .animation(.easeOut(duration: 0.15), value: isOn)
            .accessibilityHidden(true)
    }
}
