import ShuttleCore
import SwiftUI

public struct AgentSettings: Identifiable {
    public let id: EngineID
    public let items: AgentDefaultsItems
    /// The engine's sentence about its installed CLI.
    public let advisory: String?
    /// One line about the CLI in use, and where it is.
    public let installation: String?
    public let installationPath: String?
    public let update: CLIUpdate?
    /// How many message types the agent sent that Shuttle didn't know, and the list to copy.
    public let drift: String?
    public let driftReport: String?
    public let set: (AgentDefaults) -> Void

    public init(id: EngineID, items: AgentDefaultsItems, advisory: String?, installation: String? = nil,
                installationPath: String? = nil, update: CLIUpdate? = nil, drift: String? = nil,
                driftReport: String? = nil, set: @escaping (AgentDefaults) -> Void) {
        self.id = id
        self.items = items
        self.advisory = advisory
        self.installation = installation
        self.installationPath = installationPath
        self.update = update
        self.drift = drift
        self.driftReport = driftReport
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
                if let update = agent.update { UpdateRow(update: update) }
                if let advisory = agent.advisory { AdvisoryRow(text: advisory) }
                AgentDefaultsForm(items: agent.items, set: agent.set)
                if let drift = agent.drift { DriftRow(summary: drift, report: agent.driftReport ?? drift) }
            } header: {
                VStack(alignment: .leading, spacing: 8) {
                    if agent.id == agents.first?.id { GroupTitle("Messages") }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: agent.items.name)
                        if let installation = agent.installation {
                            Text(verbatim: installation)
                                .font(.callout.weight(.regular))
                                .foregroundStyle(ShuttleTheme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(agent.installationPath ?? "")
                        }
                    }
                }
            } footer: {
                if agent.id == agents.last?.id {
                    Text("New sessions start with these. The current defaults are the general ones; "
                        + "a project’s own settings can differ.")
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

private struct DriftRow: View {
    let summary: String
    let report: String

    var body: some View {
        HStack {
            Text(verbatim: summary)
                .foregroundStyle(ShuttleTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Copy List") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
            }
            .help("Copies the names and counts. No message text is recorded.")
        }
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
