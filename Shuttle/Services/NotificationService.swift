import AppKit
import ShuttleCore
@preconcurrency import UserNotifications

// See docs/notes/implementation-notes.md#notifications
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((SessionRef) -> Void)?

    private let center = UNUserNotificationCenter.current()
    private var isRequestingAuthorization = false
    nonisolated private static let refKey = "sessionRef"

    func install() {
        center.delegate = self
    }

    func post(_ event: SessionNoticeEvent) {
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = event.sessionTitle
        content.body = Self.body(of: event)
        content.sound = .default
        if let ref = try? JSONEncoder().encode(event.ref) { content.userInfo = [Self.refKey: ref] }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task { await deliver(request) }
    }

    static func body(of event: SessionNoticeEvent) -> String {
        let agent = event.agentName
        switch event.notice {
        case .replyFinished(let failed):
            return failed ? "\(agent) stopped with an error." : "\(agent) finished."
        case .taskFinished(let title, let failed):
            let title = title.isEmpty ? "background task" : title
            return failed ? "Failed: \(title)" : "Finished: \(title)"
        case .waiting(let isQuestion):
            return isQuestion ? "\(agent) has a question." : "\(agent) needs your approval."
        }
    }

    private func deliver(_ request: UNNotificationRequest) async {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            break
        case .notDetermined:
            guard !isRequestingAuthorization else { return }
            isRequestingAuthorization = true
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            isRequestingAuthorization = false
            guard granted else { return }
        default:
            return
        }
        try? await center.add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let data = response.notification.request.content.userInfo[Self.refKey] as? Data
        let ref = data.flatMap { try? JSONDecoder().decode(SessionRef.self, from: $0) }
        completionHandler()
        guard let ref else { return }
        Task { @MainActor in self.onOpen?(ref) }
    }
}
