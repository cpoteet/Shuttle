public enum NoticeAuthorization: Sendable {
    case allowed, undecided, blocked
}

// See docs/notes/implementation-notes.md#notifications
@MainActor
public final class NoticeQueue<Post> {
    private let authorization: @MainActor () async -> NoticeAuthorization
    private let ask: @MainActor () async -> Bool
    private let add: @MainActor (Post) async -> Void
    private var waiting: [Post] = []
    private var isDelivering = false
    private var isAsking = false

    public init(authorization: @escaping @MainActor () async -> NoticeAuthorization,
                ask: @escaping @MainActor () async -> Bool, add: @escaping @MainActor (Post) async -> Void) {
        self.authorization = authorization
        self.ask = ask
        self.add = add
    }

    public func post(_ post: Post) {
        guard !isAsking else { return }
        waiting.append(post)
        guard !isDelivering else { return }
        isDelivering = true
        Task { await deliverWaiting() }
    }

    private func deliverWaiting() async {
        while !waiting.isEmpty {
            let post = waiting.removeFirst()
            if await mayAdd() { await add(post) }
        }
        isDelivering = false
    }

    private func mayAdd() async -> Bool {
        switch await authorization() {
        case .allowed: return true
        case .blocked: return false
        case .undecided:
            waiting = []
            isAsking = true
            defer { isAsking = false }
            return await ask()
        }
    }
}
