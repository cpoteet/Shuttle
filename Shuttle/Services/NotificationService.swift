import AppKit
import ShuttleCore
import ShuttleUI
@preconcurrency import UserNotifications

// See docs/notes/implementation-notes.md#notifications
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((SessionRef) -> Void)?

    private let center = UNUserNotificationCenter.current()
    private let gate = NoticeGate()
    private lazy var queue = makeQueue()
    nonisolated private static let refKey = "sessionRef"
    nonisolated private static let options: UNAuthorizationOptions = [.alert, .sound, .badge]

    func install() {
        center.delegate = self
        Task { await addBadgePermission() }
    }

    // See docs/notes/implementation-notes.md#notifications
    private func addBadgePermission() async {
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized, settings.badgeSetting == .notSupported else { return }
        _ = try? await center.requestAuthorization(options: Self.options)
    }

    func post(_ event: SessionNoticeEvent) {
        guard gate.posts(event, isAppActive: NSApp.isActive, choices: NoticeStorage.choices(in: .standard)) else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = event.sessionTitle
        content.body = Self.body(of: event)
        content.sound = .default
        if let ref = try? JSONEncoder().encode(event.ref) { content.userInfo = [Self.refKey: ref] }
        queue.post(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    static func body(of event: SessionNoticeEvent) -> String {
        let agent = event.agentName
        switch event.notice {
        case .replyFinished(let failed, _):
            return failed ? "\(agent) stopped with an error." : "\(agent) finished."
        case .taskFinished(let title, let failed):
            let title = title.isEmpty ? "background task" : title
            return failed ? "Failed: \(title)" : "Finished: \(title)"
        case .waiting(let isQuestion):
            return isQuestion ? "\(agent) has a question." : "\(agent) needs your approval."
        }
    }

    // MARK: - Delivery

    func areBlocked() async -> Bool {
        await authorization() == .blocked
    }

    func openSystemSettings() {
        let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        guard let url = URL(string: "\(page)?id=\(Bundle.main.bundleIdentifier ?? "")") else { return }
        NSWorkspace.shared.open(url)
    }

    private func authorization() async -> NoticeAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: .allowed
        case .notDetermined: .undecided
        default: .blocked
        }
    }

    private func makeQueue() -> NoticeQueue<UNNotificationRequest> {
        NoticeQueue(authorization: { [weak self] in await self?.authorization() ?? .blocked },
                    ask: { [center] in
                        (try? await center.requestAuthorization(options: Self.options)) ?? false
                    },
                    add: { [center] request in try? await center.add(request) })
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
