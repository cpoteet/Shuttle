import SwiftUI

struct SettingsSidebar: View {
    static let width: CGFloat = 208

    let rows: [SettingsPaneRow]
    let shown: SettingsPane
    let open: (SettingsPane) -> Void
    let move: (Int) -> Void

    @Environment(\.appearsActive) private var appearsActive
    @FocusState private var isFocused

    private var agents: [SettingsPaneRow] { rows.filter { if case .agent = $0.pane { true } else { false } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows.filter { !agents.contains($0) }) { row($0) }
            if !agents.isEmpty {
                Text("Agents")
                    .font(.system(size: TypeSize.small, weight: .medium))
                    .foregroundStyle(ActivityPalette.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 18)
                    .padding(.bottom, 3)
                    .accessibilityAddTraits(.isHeader)
                ForEach(agents) { row($0) }
            }
        }
        .padding(.horizontal, SidebarMetrics.selectionInset)
        .padding(.top, 52)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(appearsActive ? ActivityPalette.panel : ActivityPalette.panelInactive)
        .overlay(alignment: .trailing) { Rectangle().fill(ActivityPalette.hairline).frame(width: 1) }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .up: move(-1)
            case .down: move(1)
            default: break
            }
        }
        .onAppear { isFocused = true }
    }

    private func row(_ row: SettingsPaneRow) -> some View {
        let isOpen = row.pane == shown
        return Button {
            open(row.pane)
            isFocused = true
        } label: {
            HStack(spacing: 9) {
                icon(of: row)
                    .foregroundStyle(isOpen ? ActivityPalette.text : ActivityPalette.secondary)
                Text(verbatim: row.title)
                    .fontWeight(isOpen ? .medium : .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let sign = row.sign {
                    Image(systemName: sign.symbol)
                        .foregroundStyle(isOpen ? ActivityPalette.text
                            : sign == .warning ? ActivityPalette.warning : ActivityPalette.link)
                        .help(sign.label)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
        }
        .buttonStyle(SidebarRowStyle(shape: ComposerLook.rowShape))
        .background { if isOpen { ComposerLook.rowShape.fill(isFocused ? ActivityPalette.selected : ActivityPalette.lit) } }
        .focusable(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.title))
        .accessibilityValue(row.sign?.label ?? "")
        .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { open(row.pane) }
    }

    @ViewBuilder private func icon(of row: SettingsPaneRow) -> some View {
        switch row.pane {
        case .appearance: Image(systemName: "circle.lefthalf.filled").frame(width: 16)
        case .notifications: Image(systemName: "bell").frame(width: 16)
        case .toolServers: Image(systemName: "powerplug").frame(width: 16)
        case .agent: AgentLogo(row.logo, size: AgentLogo.inRow)
        }
    }
}
