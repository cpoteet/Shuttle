import ShuttleCore
import SwiftUI

struct NotificationsPane: View {
    let isBlocked: Bool
    let onOpenSystemSettings: () -> Void

    @AppStorage(NoticeStorage.replies) private var replies = true
    @AppStorage(NoticeStorage.tasks) private var tasks = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaneTitle(title: "Notifications", detail: Self.detail(choices: NoticeChoices(replies: replies, tasks: tasks),
                                                                 isBlocked: isBlocked))
            if isBlocked {
                SettingsNotice(text: "Notifications are turned off for Shuttle in System Settings.") {
                    Button("Open System Settings", action: onOpenSystemSettings).buttonStyle(SettingsButtonStyle())
                }
            }
            SettingsCard {
                row("When a reply finishes", $replies)
                row("When a background task finishes or needs approval", $tasks)
            }
        }
        .settingsPane()
    }

    private func row(_ title: String, _ isOn: Binding<Bool>) -> some View {
        SettingsRow(title: title, controlSaysTitle: true) {
            Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
        }
    }

    static func detail(choices: NoticeChoices, isBlocked: Bool) -> String {
        if isBlocked { return "Your choices here wait until macOS allows notifications." }
        return choices.replies || choices.tasks ? "Shuttle tells you when something needs a look."
            : "Shuttle won’t notify you."
    }
}
