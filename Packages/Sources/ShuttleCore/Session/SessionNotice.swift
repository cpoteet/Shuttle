import Foundation

// See docs/notes/implementation-notes.md#session-notices
public enum SessionNotice: Sendable, Equatable {
    /// `followsTask`: the agent wrote it on its own after a background task's notice.
    case replyFinished(failed: Bool, followsTask: Bool)
    case taskFinished(title: String, failed: Bool)
    case waiting(isQuestion: Bool)
}

// See docs/notes/implementation-notes.md#session-notices
@MainActor
public final class NoticeGate {
    /// Task notices dropped because the app was in front, less the follow-ups since.
    private var unseenTasks: [SessionRef: Int] = [:]

    public init() {}

    public func posts(_ event: SessionNoticeEvent, isAppActive: Bool, choices: NoticeChoices) -> Bool {
        var isWanted = choices.wants(event.notice)
        switch event.notice {
        case .taskFinished where isAppActive:
            unseenTasks[event.ref, default: 0] += 1
        case .replyFinished(let failed, followsTask: true):
            if let count = unseenTasks[event.ref] {
                unseenTasks[event.ref] = count > 1 ? count - 1 : nil
                isWanted = isWanted || choices.wants(.replyFinished(failed: failed, followsTask: false))
            }
        case .taskFinished, .waiting, .replyFinished:
            break
        }
        return isWanted && !isAppActive
    }
}

/// The user's two notification switches.
public struct NoticeChoices: Sendable, Equatable {
    public var replies: Bool
    public var tasks: Bool

    public init(replies: Bool = true, tasks: Bool = true) {
        self.replies = replies
        self.tasks = tasks
    }

    // See docs/notes/implementation-notes.md#session-notices
    public func wants(_ notice: SessionNotice) -> Bool {
        switch notice {
        case .taskFinished, .waiting: tasks
        case .replyFinished(failed: true, let followsTask): replies || (tasks && followsTask)
        case .replyFinished(failed: false, followsTask: true): replies && !tasks
        case .replyFinished(failed: false, followsTask: false): replies
        }
    }
}
