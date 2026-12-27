import Foundation

/// One line of the thread about another session: what it said, or that it started, finished or was told something.
public struct SessionLine: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case received
        /// `failure`: why it wasn't delivered; nil when it was.
        case sent(failure: String?)
        case started, brief, finished, failed
        /// It came from a session in another permission mode, so the agent hasn't seen it.
        case held
        /// Shuttle stopped the family's sessions from setting each other off.
        case paused
    }

    public let id: String
    public let kind: Kind
    public let name: String
    /// The other session's id as its agent knows it; nil when it can't be told.
    public let sessionID: String?
    public let text: String
    public let at: Date?
    /// The tool call this line stands in for.
    public let toolCallID: String?

    public init(id: String, kind: Kind, name: String, sessionID: String? = nil, text: String = "", at: Date? = nil,
                toolCallID: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.sessionID = sessionID
        self.text = text
        self.at = at
        self.toolCallID = toolCallID
    }

    /// Something another session brought in, as "New" counts it.
    public var isIncoming: Bool {
        switch kind {
        case .received, .brief, .finished, .failed, .held: true
        case .sent, .started, .paused: false
        }
    }
}

/// What a session may do with other sessions.
public enum FamilyRole: String, Sendable, Codable {
    /// Starts sub-sessions, and wakes them.
    case parent
    /// Wakes its family, and starts nothing.
    case child
}

/// What an agent asks Shuttle to do for it; answered with `LiveSession.answer(_:with:)`.
public struct FamilyRequest: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// `isAskedFor`: the user told the agent to start one. `model`: only when the user named one.
        case start(title: String, brief: String, model: String?, isAskedFor: Bool)
        /// The family's sessions and how they stand, after waking `wake` when it names one.
        case family(wake: String?)
    }

    public let id: String
    public let toolCallID: String?
    public let kind: Kind

    public init(id: String, toolCallID: String?, kind: Kind) {
        self.id = id
        self.toolCallID = toolCallID
        self.kind = kind
    }
}

public struct FamilyAnswer: Sendable, Equatable {
    public let text: String
    public let isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

/// Who started a session, by the ids their agent knows.
public struct SessionLink: Sendable, Equatable, Codable {
    public let parentID: String
    /// Shown under its parent, and otherwise a session like any other.
    public let isSideChat: Bool
    /// Set for a fork made in Shuttle.
    public var fork: SessionFork?

    public init(parentID: String, isSideChat: Bool = false, fork: SessionFork? = nil) {
        self.parentID = parentID
        self.isSideChat = isSideChat
        self.fork = fork
    }
}

public struct SessionFork: Sendable, Equatable, Codable {
    /// The last message of the user's that was copied; nil when none was.
    public var after: UUID?
    /// The original's name then, which the fork has until it gets its own.
    public let title: String
    /// What the agent called the original, since its copy has that too.
    public let agentTitle: String?

    public init(after: UUID?, title: String, agentTitle: String? = nil) {
        self.after = after
        self.title = title
        self.agentTitle = agentTitle
    }
}

/// What another app that runs the same agent knows about its sessions, by the ids the agent knows.
public struct CompanionRecords: Sendable, Equatable {
    public var links: [String: SessionLink]
    /// When the user last had the session in front of them there.
    public var seenAt: [String: Date]

    public init(links: [String: SessionLink] = [:], seenAt: [String: Date] = [:]) {
        self.links = links
        self.seenAt = seenAt
    }
}
