import ShuttleCore
import SwiftUI

struct AgentPane: View {
    let agent: AgentSettings

    private var items: AgentDefaultsItems { agent.items }

    var body: some View {
        if let step = agent.setup { AgentSetupPane(agent: agent, step: step) } else { settings }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(title: items.name, detail: "New sessions start with these choices.",
                      logo: AgentLogo(agent.logo, size: AgentLogo.inTitle))
            if let advisory = agent.advisory { SettingsNotice(text: advisory) { EmptyView() } }
            choices
            Text(verbatim: "Default follows \(items.name)’s own general settings. A project’s settings can differ.")
                .font(.system(size: TypeSize.small))
                .foregroundStyle(ActivityPalette.secondary)
                .padding(.horizontal, 2)
                .padding(.top, 8)
            if agent.productLine != nil || agent.update != nil || agent.drift != nil { commandLineTool }
        }
        .settingsPane()
    }

    private var choices: some View {
        SettingsCard {
            SettingsRow(title: "Model", controlSaysTitle: true) {
                ChoiceMenu(title: "Model", choices: items.models, more: items.moreModels,
                           selection: items.selectedModel) { agent.set(items.choosing(model: $0)) }
            }
            SettingsRow(title: "Effort", controlSaysTitle: true) { menu("Effort", items.efforts, \.effort) }
            if items.showsFast {
                SettingsRow(title: "Fast mode", controlSaysTitle: true) { menu("Fast mode", items.fastChoices, \.fastMode) }
            }
            SettingsRow(title: "Permission mode", detail: items.modeSummary, controlSaysTitle: true) {
                menu("Permission mode", items.permissionModes, \.permissionMode)
            }
        }
    }

    private func menu<Value>(_ title: String, _ choices: [AgentDefaultsItems.Option<Value>],
                             _ field: WritableKeyPath<AgentDefaults, Value?>) -> some View {
        ChoiceMenu(title: title, choices: choices, selection: items.defaults[keyPath: field]) { value in
            var changed = items.defaults
            changed[keyPath: field] = value
            agent.set(changed)
        }
    }

    @ViewBuilder private var commandLineTool: some View {
        Text("Command line tool")
            .fontWeight(.semibold)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 2)
            .padding(.top, 20)
            .padding(.bottom, 7)
        SettingsCard {
            if let product = agent.productLine {
                SettingsRow(title: product, detail: agent.statusLine) {
                    if let path = agent.installationPath {
                        Text(verbatim: path)
                            .font(.system(size: TypeSize.small, design: .monospaced))
                            .foregroundStyle(ActivityPalette.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(Text(verbatim: path))
                    }
                }
            }
            if let update = agent.update {
                SettingsRow(title: update.text, detail: "Copies the Homebrew command that installs it.") {
                    CopyButton(title: "Copy", text: update.command)
                        .buttonStyle(SettingsButtonStyle())
                        .help(Text(verbatim: update.command))
                }
            }
            if let drift = agent.drift {
                SettingsRow(title: drift, detail: "Copies names and counts, no message text.") {
                    CopyButton(title: "Copy List", text: agent.driftReport ?? drift)
                        .buttonStyle(SettingsButtonStyle())
                }
            }
        }
    }
}

/// A picker whose label can shorten and turn quiet while nothing is chosen.
private struct ChoiceMenu<Value: Hashable & Sendable>: View {
    let title: String
    let choices: [AgentDefaultsItems.Option<Value>]
    var more: [AgentDefaultsItems.Option<Value>] = []
    let selection: Value?
    let set: (Value?) -> Void

    private var shown: String { AgentDefaultsItems.title(of: selection, in: choices + more) }

    var body: some View {
        Menu {
            Picker(title, selection: Binding(get: { selection }, set: { set($0) })) {
                rows(choices)
                if !more.isEmpty {
                    Divider()
                    rows(more)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Text(verbatim: shown)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(selection == nil ? ActivityPalette.secondary : ActivityPalette.text)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.symbol(9, .medium))
                    .foregroundStyle(ActivityPalette.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help(Text(verbatim: shown))
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: shown))
    }

    private func rows(_ choices: [AgentDefaultsItems.Option<Value>]) -> some View {
        ForEach(choices) { Text(verbatim: $0.title).tag($0.value) }
    }
}

extension AgentSettings {
    private static let separator = " · "

    /// The product and its version, the first part of the line about the installed CLI.
    var productLine: String? { installation?.components(separatedBy: Self.separator).first }

    var statusLine: String? {
        // The path stands beside it.
        installation.map {
            $0.components(separatedBy: Self.separator).dropFirst().filter { $0 != installationPath }
                .joined(separator: Self.separator)
        }
    }
}
