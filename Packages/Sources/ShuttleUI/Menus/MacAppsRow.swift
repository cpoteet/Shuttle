import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#mac-apps-for-claude
nonisolated struct MacAppsChoice: Equatable {
    static let name = "Computer use"
    static let symbol = "cursorarrow.rays"

    /// nil until it is known.
    let state: AppControlState?
    let isOn: Bool
    var waiting: ToolServerRows.Waiting?

    /// Off is always possible.
    var canToggle: Bool { isOn || missing == nil }

    var detail: String {
        if let missing { return missing }
        return switch waiting {
        case .reply: "After this reply"
        case .work: "After running work"
        case nil: isOn ? "Only in this session" : "Uses your Mac’s apps"
        }
    }

    private var missing: String? { if case .missing(let what) = state { what } else { nil } }
}

@MainActor @Observable
final class MacAppsState {
    private(set) var state: AppControlState?

    /// nil for an agent that has no such choice.
    func choice(of source: ToolServersSource?) -> MacAppsChoice? {
        guard let source, source.workspace.engineDescriptors.first(where: { $0.id == source.ref.engine })?
            .capabilities.canBeGivenMacApps == true else { return nil }
        let model = source.controller.model
        return MacAppsChoice(state: state, isOn: model.usesMacApps,
                             waiting: model.macAppsWait ? model.isTurnRunning ? .reply : .work : nil)
    }

    func read(_ source: ToolServersSource?) async {
        guard let source, choice(of: source) != nil else { return }
        state = await source.workspace.appControlState(of: source.ref.engine)
    }

    func toggle(_ source: ToolServersSource?) {
        guard let source, let choice = choice(of: source), choice.canToggle else { return }
        Task { await source.workspace.setMacApps(!choice.isOn, in: source.ref) }
    }
}

struct MacAppsRow: View {
    let choice: MacAppsChoice
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: MacAppsChoice.symbol)
                    .font(.symbol(13))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: MacAppsChoice.name)
                    Text(verbatim: choice.detail)
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ActivityPalette.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                toggle(set: { _ in })
                    .controlSize(.mini)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(MenuRowStyle(isHighlighted: isSelected))
        .disabled(!choice.canToggle)
        .accessibilityRepresentation { toggle(set: { _ in action() }).disabled(!choice.canToggle) }
    }

    private func toggle(set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding { choice.isOn } set: { set($0) }) { Text(verbatim: MacAppsChoice.name) }
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityValue(Text(verbatim: "\(choice.isOn ? "On" : "Off"), \(choice.detail)"))
    }
}

/// Stands in the message box's bar while the session has the Mac's apps.
public struct MacAppsChip: View {
    private let agentName: String
    private let action: () -> Void

    public init(agentName: String, action: @escaping () -> Void) {
        self.agentName = agentName
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ComposerChipLabel(MacAppsChoice.name, systemImage: MacAppsChoice.symbol, tone: .secondary)
        }
        .buttonStyle(ComposerChipButtonStyle())
        .help("\(agentName) can click and type in your Mac’s apps, and asks before it uses one")
    }
}
