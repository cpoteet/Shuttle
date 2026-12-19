import Foundation

public struct AgentQuestion: Sendable, Equatable {
    public struct Option: Sendable, Equatable {
        public let label: String
        public let detail: String?

        public init(label: String, detail: String?) {
            self.label = label
            self.detail = detail
        }
    }

    public let question: String
    public let header: String?
    public let options: [Option]
    public let allowsMultiple: Bool

    public init(question: String, header: String?, options: [Option], allowsMultiple: Bool) {
        self.question = question
        self.header = header
        self.options = options
        self.allowsMultiple = allowsMultiple
    }
}

public struct ApprovalRequest: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case tool(name: String, summary: String, detail: String?, canAllowForSession: Bool)
        case questions([AgentQuestion])
        case plan(text: String)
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

/// `.plan` takes `.allow` or `.deny`; `.questions` takes `.answer` (question text to chosen labels) or `.deny`.
public enum ApprovalDecision: Sendable, Equatable {
    case allow
    case allowForSession
    case deny(message: String)
    case answer([String: [String]])
}

/// Thrown by `LiveSession.respond` when the request was withdrawn or already answered.
public struct ApprovalNotPending: Error, Equatable {
    public init() {}
}
