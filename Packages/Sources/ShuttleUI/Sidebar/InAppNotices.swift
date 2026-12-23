import Foundation
import ShuttleCore

/// What the window itself shows of a notice: a lit row, and a pill when the session needs the user.
@MainActor @Observable
public final class InAppNotices {
    public private(set) var lit: Set<SessionRef> = []
    public private(set) var pill: SessionNoticeEvent?

    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var shownCount = 0
    @ObservationIgnored private var latest: [SessionRef: Int] = [:]
    private static let time = Duration.seconds(5)

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// `status`: the session's, once the notice's event is taken in.
    public func show(_ event: SessionNoticeEvent, status: SessionStatus, viewed: SessionRef?, isInFront: Bool,
                     choices: NoticeChoices) {
        guard isInFront, viewed?.engine != event.ref.engine || viewed?.sessionID != event.ref.sessionID else { return }
        let needsUser: Bool
        switch event.notice {
        case .taskFinished:
            guard status == .finished else { return }
            needsUser = false
        case .replyFinished(let failed, _): needsUser = failed
        case .waiting: needsUser = true
        }
        let ref = event.ref
        lit.insert(ref)
        if needsUser && choices.wants(event.notice) { pill = event }
        shownCount += 1
        let count = shownCount
        latest[ref] = count
        let sleep = sleep
        Task { [weak self] in
            try? await sleep(Self.time)
            guard let self, latest[ref] == count else { return }
            dismiss(ref)
        }
    }

    public func dismiss(_ ref: SessionRef) {
        latest[ref] = nil
        lit.remove(ref)
        if pill?.ref == ref { pill = nil }
    }

    /// The pill while its session still needs the user.
    public func visiblePill(status: (SessionRef) -> SessionStatus) -> SessionNoticeEvent? {
        pill.flatMap { status($0.ref).needsYou ? $0 : nil }
    }
}
