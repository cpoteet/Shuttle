import Foundation

// See docs/notes/implementation-notes.md#session-notices
public enum SessionNotice: Sendable, Equatable {
    case replyFinished(failed: Bool)
    case taskFinished(title: String, failed: Bool)
    case waiting(isQuestion: Bool)
}
