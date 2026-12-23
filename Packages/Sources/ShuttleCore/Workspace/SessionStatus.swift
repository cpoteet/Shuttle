import Foundation

// See docs/notes/implementation-notes.md#session-status
public enum SessionStatus: Sendable, Equatable {
    case approval, question, failed, working, finished, idle

    public var needsYou: Bool {
        switch self {
        case .approval, .question, .failed: true
        case .working, .finished, .idle: false
        }
    }
}

/// What outlives the agent's process: a reply or an error the user has not seen.
struct SessionMark: Codable, Equatable {
    enum Kind: String, Codable { case finished, failed }

    var kind: Kind
    var since: Date
    /// Set with "Mark as Unread", so coming back to Shuttle doesn't clear it.
    var isManual = false
    /// What went wrong, for a session opened after its process is gone.
    var message: String?
}

public struct StatusRow: Identifiable, Equatable, Sendable {
    /// Not the ref itself, which a list may already use for the session's row in its folder.
    public struct ID: Hashable, Sendable { let ref: SessionRef }

    public var id: ID { ID(ref: session.ref) }
    public let session: SidebarSession
    public let folderName: String
    public let status: SessionStatus
    public let since: Date

    public init(session: SidebarSession, folderName: String, status: SessionStatus, since: Date) {
        self.session = session
        self.folderName = folderName
        self.status = status
        self.since = since
    }
}

public struct StatusGroups: Equatable, Sendable {
    public var needsYou: [StatusRow] = []
    public var working: [StatusRow] = []
    public var finished: [StatusRow] = []

    public var isEmpty: Bool { needsYou.isEmpty && working.isEmpty && finished.isEmpty }

    public init() {}

    init(_ rows: [StatusRow]) {
        let oldestFirst = rows.sorted { ($0.since, $0.id.ref.sessionID) < ($1.since, $1.id.ref.sessionID) }
        needsYou = [SessionStatus.approval, .question, .failed].flatMap { status in
            oldestFirst.filter { $0.status == status }
        }
        working = oldestFirst.filter { $0.status == .working }
        finished = oldestFirst.reversed().filter { $0.status == .finished }
    }
}
