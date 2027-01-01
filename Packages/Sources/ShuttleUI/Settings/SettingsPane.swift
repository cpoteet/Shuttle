import ShuttleCore

public nonisolated enum SettingsPane: Hashable, Sendable {
    case appearance
    case notifications
    case toolServers
    case agent(EngineID)

    /// Itself, or Appearance when its agent is gone.
    func shown(in rows: [SettingsPaneRow]) -> SettingsPane {
        rows.contains { $0.pane == self } ? self : .appearance
    }

    func moved(by step: Int, in rows: [SettingsPaneRow]) -> SettingsPane {
        let pane = shown(in: rows)
        guard let index = rows.firstIndex(where: { $0.pane == pane }) else { return pane }
        return rows[min(max(index + step, 0), rows.count - 1)].pane
    }
}

nonisolated enum SettingsSign: Sendable {
    case warning
    case update

    var label: String {
        switch self {
        case .warning: "Warning"
        case .update: "Update available"
        }
    }

    var symbol: String {
        switch self {
        case .warning: "exclamationmark.triangle.fill"
        case .update: "arrow.down.circle"
        }
    }
}

nonisolated struct SettingsPaneRow: Identifiable, Equatable {
    let pane: SettingsPane
    let title: String
    var logo: EngineLogo?
    var sign: SettingsSign?

    var id: SettingsPane { pane }

    @MainActor static func all(agents: [AgentSettings], notificationsBlocked: Bool) -> [SettingsPaneRow] {
        [SettingsPaneRow(pane: .appearance, title: "Appearance"),
         SettingsPaneRow(pane: .notifications, title: "Notifications", sign: notificationsBlocked ? .warning : nil)]
            + (agents.allSatisfy { $0.setup != nil } ? [] : [SettingsPaneRow(pane: .toolServers, title: "MCP servers")])
            + agents.map { agent in
                guard agent.setup == nil else {
                    return SettingsPaneRow(pane: .agent(agent.id), title: "Set up \(agent.items.name)", logo: agent.logo)
                }
                return SettingsPaneRow(pane: .agent(agent.id), title: agent.items.name, logo: agent.logo,
                                       sign: agent.advisory != nil ? .warning : agent.update != nil ? .update : nil)
            }
    }
}
