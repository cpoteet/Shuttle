import ShuttleCore
import SwiftUI

public struct AgentSettings: Identifiable {
    public let id: EngineID
    public let items: AgentDefaultsItems
    public let logo: EngineLogo?
    /// The engine's sentence about its installed CLI.
    public let advisory: String?
    /// One line about the CLI in use, and where it is.
    public let installation: String?
    public let installationPath: String?
    public let update: CLIUpdate?
    /// How many message types the agent sent that Shuttle didn't know, and the list to copy.
    public let drift: String?
    public let driftReport: String?
    /// What the agent needs before it works; the pane then has nothing else.
    public let setup: SetupStep?
    public let setupActions: SetupActions?
    public let set: (AgentDefaults) -> Void

    public init(id: EngineID, items: AgentDefaultsItems, logo: EngineLogo? = nil, advisory: String?, installation: String? = nil,
                installationPath: String? = nil, update: CLIUpdate? = nil, drift: String? = nil,
                driftReport: String? = nil, setup: SetupStep? = nil, setupActions: SetupActions? = nil,
                set: @escaping (AgentDefaults) -> Void) {
        self.id = id
        self.items = items
        self.logo = logo
        self.advisory = advisory
        self.installation = installation
        self.installationPath = installationPath
        self.update = update
        self.drift = drift
        self.driftReport = driftReport
        self.setup = setup
        self.setupActions = setupActions
        self.set = set
    }
}

/// User defaults keys of the two notification switches; both are on when unset.
public nonisolated enum NoticeStorage {
    public static let replies = "notifyReplies"
    public static let tasks = "notifyTasks"

    public static func choices(in defaults: UserDefaults) -> NoticeChoices {
        func isOn(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        return NoticeChoices(replies: isOn(replies), tasks: isOn(tasks))
    }
}

// See docs/notes/implementation-notes.md#settings
public struct SettingsView: View {
    public static let size = CGSize(width: 800, height: 628)

    private let agents: [AgentSettings]
    private let toolServers: [AgentToolServers]
    private let notificationsBlocked: Bool
    private let onOpenSystemSettings: () -> Void
    @Binding private var pane: SettingsPane

    public init(agents: [AgentSettings], toolServers: [AgentToolServers] = [], notificationsBlocked: Bool, onOpenSystemSettings: @escaping () -> Void,
                pane: Binding<SettingsPane>) {
        self.agents = agents
        self.toolServers = toolServers
        self.notificationsBlocked = notificationsBlocked
        self.onOpenSystemSettings = onOpenSystemSettings
        _pane = pane
    }

    public var body: some View {
        let rows = SettingsPaneRow.all(agents: agents, notificationsBlocked: notificationsBlocked)
        let shown = pane.shown(in: rows)
        HStack(spacing: 0) {
            SettingsSidebar(rows: rows, shown: shown) { pane = $0 } move: { pane = pane.moved(by: $0, in: rows) }
            ZStack {
                ScrollView { content(of: shown) }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(shown)
                    .transition(.opacity)
            }
            .animation(Motion.swap.fade(), value: shown)
        }
        .font(.system(size: TypeSize.body))
        .foregroundStyle(ActivityPalette.text)
        .background(ActivityPalette.window)
    }

    @ViewBuilder private func content(of pane: SettingsPane) -> some View {
        switch pane {
        case .appearance: AppearancePane()
        case .notifications:
            NotificationsPane(isBlocked: notificationsBlocked, onOpenSystemSettings: onOpenSystemSettings)
        case .toolServers: ToolServersPane(agents: toolServers)
        case let .agent(id):
            if let agent = agents.first(where: { $0.id == id }) { AgentPane(agent: agent) }
        }
    }
}
