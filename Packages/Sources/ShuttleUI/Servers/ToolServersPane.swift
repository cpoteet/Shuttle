import ShuttleCore
import SwiftUI

/// The tool servers an agent's new sessions start with.
public struct AgentToolServers: Identifiable {
    public let id: EngineID
    let name: String
    let rows: ToolServerRows
    let accountServersAreOff: Bool
    let isUnread: Bool
    let isKnown: Bool
    let icons: ToolServerIcons
    let set: (ToolServer, Bool) -> Void
    let signIn: (ToolServer) -> Void
    /// The reason when it didn't work.
    let turnOnAccountServers: (_ exceptInTerminal: Bool) async -> String?
    let terminalStartupFile: () -> URL?

    /// One per registered engine, read from the workspace as it is now.
    @MainActor public static func all(in workspace: Workspace) -> [AgentToolServers] {
        workspace.engineDescriptors.map { engine in
            let list = workspace.toolServers(of: engine.id, in: nil)
            return AgentToolServers(
                id: engine.id, name: engine.displayName,
                rows: ToolServerRows(list: list, choices: workspace.serverDefaults(for: engine.id),
                                     signIns: workspace.signIns(of: engine.id),
                                     agentName: engine.displayName),
                accountServersAreOff: list?.accountServersAreOff == true,
                isUnread: workspace.toolServersAreUnread(of: engine.id, in: nil), isKnown: list != nil,
                icons: .of(workspace),
                set: { workspace.setServerDefault($0, on: $1, for: engine.id) },
                signIn: { workspace.pressSignIn(to: $0.id, of: engine.id, from: nil) },
                turnOnAccountServers: { await workspace.turnOnAccountServers(of: engine.id, exceptInTerminal: $0) },
                terminalStartupFile: { workspace.terminalStartupFile(of: engine.id) })
        }
    }
}

struct ToolServersPane: View {
    let agents: [AgentToolServers]
    @AppStorage("toolServersAgent") private var chosen = ""
    @State private var asksToTurnOn = false
    @State private var isTurningOn = false
    @State private var terminalFile: URL?
    @State private var keepsOutOfTerminal = false
    @State private var problem: String?

    private var agent: AgentToolServers? { agents.first { $0.id.rawValue == chosen } ?? agents.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(title: "MCP servers",
                      detail: "Choose what new sessions start with. You can change it in any session.")
            if let agent {
                HStack(spacing: 12) {
                    if agents.count > 1 {
                        SegmentedChoice(title: "Agent", choices: agents.map { ($0.id.rawValue, $0.name) },
                                        selection: Binding { agent.id.rawValue } set: { chosen = $0 })
                    }
                    Spacer(minLength: 0)
                    if let total = agent.rows.total {
                        Text(verbatim: total)
                            .font(.system(size: TypeSize.small))
                            .foregroundStyle(ActivityPalette.secondary)
                            .monospacedDigit()
                    }
                }
                servers(of: agent)
            }
        }
        .settingsPane()
        .onChange(of: agent?.id) { problem = nil }
        .task(id: agent?.id) { terminalFile = agent?.terminalStartupFile() }
    }

    @ViewBuilder private func servers(of agent: AgentToolServers) -> some View {
        if agent.accountServersAreOff {
            title("Connectors")
            SettingsCard {
                SettingsRow(title: "Connectors are turned off", detail: problem) {
                    Button("Turn On…") { asksToTurnOn = true }
                        .buttonStyle(SettingsButtonStyle())
                        .disabled(isTurningOn)
                }
            }
            .confirmationDialog("Turn on connectors for \(agent.name)?", isPresented: $asksToTurnOn) {
                Button("Turn On") { turnOn(agent) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: Self.warning(agentName: agent.name, terminalFile: terminalFile))
            }
            .offersTerminalChoice(terminalFile != nil, isOn: $keepsOutOfTerminal)
        }
        let groups = agent.rows.groups(agentName: agent.name)
        if groups.isEmpty {
            ToolServersPlaceholder(isUnread: agent.isUnread, isKnown: agent.isKnown).padding(.top, 24)
        }
        ForEach(groups, id: \.title) { group in
            title(group.title)
            SettingsCard {
                ForEach(group.rows) { row in
                    HStack(spacing: 12) {
                        ToolServerIconView(server: row.server, icons: agent.icons, side: 26)
                        SettingsRow(title: row.server.name, detail: row.detail, controlSaysTitle: row.server.canSwitch) {
                            HStack(spacing: 12) {
                                if row.needsSignIn {
                                    ServerSignInButton(serverName: row.server.name, state: row.signIn) { agent.signIn(row.server) }
                                        .buttonStyle(SettingsButtonStyle())
                                }
                                if row.server.canSwitch { ToolServerSwitch(row: row) { agent.set(row.server, $0) } }
                            }
                        }
                    }
                    .help(Text(verbatim: row.help ?? ""))
                }
            }
        }
    }

    nonisolated static func warning(agentName: String, terminalFile: URL?) -> String {
        let warning = "This changes \(agentName)’s own settings, so your connectors also load in Terminal and in "
            + "other apps that use \(agentName). In Shuttle they stay off until you turn them on."
        guard let terminalFile else { return warning }
        return warning + "\n\nTo keep them off in new Terminal windows, Shuttle can add a line to ~/\(terminalFile.lastPathComponent). "
            + "Close the ones that are open."
    }

    private func title(_ text: String) -> some View {
        Text(verbatim: text)
            .fontWeight(.semibold)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 2)
            .padding(.top, 20)
            .padding(.bottom, 7)
    }

    private func turnOn(_ agent: AgentToolServers) {
        isTurningOn = true
        Task {
            problem = await agent.turnOnAccountServers(terminalFile != nil && keepsOutOfTerminal)
            isTurningOn = false
        }
    }
}

private extension View {
    @ViewBuilder func offersTerminalChoice(_ isOffered: Bool, isOn: Binding<Bool>) -> some View {
        if isOffered {
            dialogSuppressionToggle("Keep them off in Terminal", isSuppressed: isOn)
        } else {
            self
        }
    }
}
