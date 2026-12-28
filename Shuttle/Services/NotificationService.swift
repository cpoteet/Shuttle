import AppKit
import ShuttleCore
import ShuttleUI
@preconcurrency import UserNotifications

// See docs/notes/implementation-notes.md#notifications
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    private struct Post {
        let id: String
        let event: SessionNoticeEvent
    }

    var onOpen: ((SessionRef) -> Void)?

    private let answers: NoticeAnswers
    private let center = UNUserNotificationCenter.current()
    private let gate = NoticeGate()
    private lazy var queue = makeQueue()
    nonisolated private static let refKey = "sessionRef"
    nonisolated private static let waitPrefix = "approval-"
    nonisolated private static let category = "approval"
    nonisolated private static let allowAction = "allow"
    nonisolated private static let denyAction = "deny"
    nonisolated private static let options: UNAuthorizationOptions = [.alert, .sound, .badge]

    init(workspace: Workspace) {
        answers = NoticeAnswers(workspace: workspace) { ids in
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
        super.init()
    }

    func install() {
        center.delegate = self
        let actions = [(Self.allowAction, "Allow"), (Self.denyAction, "Deny")].map { id, title in
            UNNotificationAction(identifier: id, title: title, options: .authenticationRequired)
        }
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: actions, intentIdentifiers: []),
        ])
        Task {
            await removeLeftovers()
            await addBadgePermission()
        }
    }

    /// From a run that didn't quit by itself.
    private func removeLeftovers() async {
        let ids = await center.deliveredNotifications().map(\.request.identifier)
        let old = ids.filter { $0.hasPrefix(Self.waitPrefix) && !answers.isOpen($0) }
        center.removeDeliveredNotifications(withIdentifiers: old)
    }

    func withdrawWaits() {
        center.removeDeliveredNotifications(withIdentifiers: answers.openIDs)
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
        var id = UUID().uuidString
        if case .waiting(let request) = event.notice {
            id = Self.waitPrefix + id
            answers.track(id, request, of: event.ref)
        }
        queue.post(Post(id: id, event: event))
    }

    private func deliver(_ post: Post) async {
        let settings = await center.notificationSettings()
        let isWait = if case .waiting = post.event.notice { true } else { false }
        guard !isWait || answers.isOpen(post.id) else { return }
        let content = Self.content(of: post.event, showsText: settings.showPreviewsSetting != .never)
        try? await center.add(UNNotificationRequest(identifier: post.id, content: content, trigger: nil))
        if isWait, !answers.isOpen(post.id) { center.removeDeliveredNotifications(withIdentifiers: [post.id]) }
    }

    private static func content(of event: SessionNoticeEvent, showsText: Bool) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = event.sessionTitle
        content.body = body(of: event)
        content.sound = .default
        if let ref = try? JSONEncoder().encode(event.ref) { content.userInfo = [refKey: ref] }
        if showsText, case .waiting(let request) = event.notice, let body = ApprovalNotice.body(for: request) {
            content.subtitle = "\(event.agentName) needs your approval"
            content.body = body
            content.categoryIdentifier = category
        }
        return content
    }

    static func body(of event: SessionNoticeEvent) -> String {
        let agent = event.agentName
        switch event.notice {
        case .replyFinished(let failed, _):
            return failed ? "\(agent) stopped with an error." : "\(agent) finished."
        case .taskFinished(let title, let failed):
            let title = title.isEmpty ? "background task" : title
            return failed ? "Failed: \(title)" : "Finished: \(title)"
        case .waiting(let request):
            if case .questions = request.kind { return "\(agent) has a question." }
            return "\(agent) needs your approval."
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

    private func makeQueue() -> NoticeQueue<Post> {
        NoticeQueue(authorization: { [weak self] in await self?.authorization() ?? .blocked },
                    ask: { [center] in
                        (try? await center.requestAuthorization(options: Self.options)) ?? false
                    },
                    add: { [weak self] post in await self?.deliver(post) })
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        let id = request.identifier
        let data = request.content.userInfo[Self.refKey] as? Data
        let action = response.actionIdentifier
        completionHandler()
        Task { @MainActor in
            switch action {
            case UNNotificationDefaultActionIdentifier:
                if let ref = data.flatMap({ try? JSONDecoder().decode(SessionRef.self, from: $0) }) { onOpen?(ref) }
            case Self.allowAction: await answers.answer(id, with: ApprovalNotice.allow)
            case Self.denyAction: await answers.answer(id, with: ApprovalNotice.deny)
            default: break
            }
        }
    }
}
