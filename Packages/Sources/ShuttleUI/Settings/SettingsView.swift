import ShuttleCore
import SwiftUI

public struct AgentSettings: Identifiable {
    public let id: EngineID
    public let items: AgentDefaultsItems
    /// The engine's sentence about its installed CLI.
    public let advisory: String?
    public let set: (AgentDefaults) -> Void

    public init(id: EngineID, items: AgentDefaultsItems, advisory: String?,
                set: @escaping (AgentDefaults) -> Void) {
        self.id = id
        self.items = items
        self.advisory = advisory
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
    private let agents: [AgentSettings]
    private let notificationsBlocked: Bool
    private let onOpenSystemSettings: () -> Void

    @AppStorage(ThreadDensity.storageKey) private var density = ThreadDensity.defaultValue
    @AppStorage(NoticeStorage.replies) private var notifyReplies = true
    @AppStorage(NoticeStorage.tasks) private var notifyTasks = true

    public init(agents: [AgentSettings], notificationsBlocked: Bool, onOpenSystemSettings: @escaping () -> Void) {
        self.agents = agents
        self.notificationsBlocked = notificationsBlocked
        self.onOpenSystemSettings = onOpenSystemSettings
    }

    public var body: some View {
        Form {
            messages
            notifications
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    // MARK: - Messages

    @ViewBuilder private var messages: some View {
        ForEach(agents) { agent in
            Section {
                if let advisory = agent.advisory { AdvisoryRow(text: advisory) }
                AgentDefaultsForm(items: agent.items, set: agent.set)
            } header: {
                VStack(alignment: .leading, spacing: 8) {
                    if agent.id == agents.first?.id { GroupTitle("Messages") }
                    Text(verbatim: agent.items.name)
                }
            } footer: {
                if agent.id == agents.last?.id {
                    Text("New sessions start with these. “Agent’s default” uses the agent’s own settings.")
                }
            }
        }
        Section {
            Picker("Show tool activity", selection: $density) {
                ForEach(ThreadDensity.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            if agents.isEmpty { GroupTitle("Messages") }
        }
    }

    // MARK: - Notifications

    private var notifications: some View {
        Section {
            Toggle("When a reply finishes", isOn: $notifyReplies)
            Toggle("When a background task finishes or needs approval", isOn: $notifyTasks)
            if notificationsBlocked {
                HStack {
                    Text("Notifications are turned off for Shuttle in System Settings.")
                        .foregroundStyle(ShuttleTheme.secondaryText)
                    Spacer(minLength: 8)
                    Button("Open System Settings", action: onOpenSystemSettings)
                }
            }
        } header: {
            GroupTitle("Notifications")
        }
    }
}

private struct GroupTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct AdvisoryRow: View {
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(ShuttleTheme.warning)
        }
        .font(.callout)
    }
}
