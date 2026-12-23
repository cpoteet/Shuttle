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
    /// May be left without an answer, which then isn't in the answers.
    public let isOptional: Bool
    /// Its answer is typed hidden and never shown.
    public let isSecret: Bool
    /// Whether an answer of the user's own words is taken beside the options.
    public let allowsOther: Bool

    public init(question: String, header: String?, options: [Option], allowsMultiple: Bool, isOptional: Bool = false,
                isSecret: Bool = false, allowsOther: Bool = true) {
        self.question = question
        self.header = header
        self.options = options
        self.allowsMultiple = allowsMultiple
        self.isOptional = isOptional
        self.isSecret = isSecret
        self.allowsOther = allowsOther
    }
}

/// An approval that also switches the session's permission mode, with the engine's wording for it.
public struct ModeSwitch: Sendable, Equatable {
    public let title: String
    public let modeID: String

    public init(title: String, modeID: String) {
        self.title = title
        self.modeID = modeID
    }
}

/// Where a request of a session without a folder would save.
public enum SavePlace: Sendable, Equatable {
    /// Shuttle can't tell where a command writes.
    case command
    case file
    /// Shuttle's own folder: no folder was chosen yet.
    case ownFolder
}

public struct ApprovalRequest: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// `sessionRule`: what "Allow for session" grants, as display text; nil when it is not offered.
        case tool(name: String, summary: String, detail: String?, sessionRule: String?, switchMode: ModeSwitch?)
        case questions([AgentQuestion])
        /// `approvals` in the order the card offers them.
        case plan(text: String, approvals: [ModeSwitch])
    }

    public let id: String
    public let toolCallID: String?
    public let kind: Kind
    /// The subagent that asks; nil when it is the session's own agent.
    public let requester: String?
    public let toolKind: ToolKind?
    /// The files an edit would touch, as absolute paths.
    public let files: [String]
    /// Set by the session core, only without a folder.
    public let place: SavePlace?
    /// A web address the request asks the user to open.
    public let link: URL?
    /// Whether a no can say what to do instead.
    public let takesNote: Bool

    public init(id: String, toolCallID: String?, kind: Kind, requester: String? = nil, toolKind: ToolKind? = nil,
                files: [String] = [], place: SavePlace? = nil, link: URL? = nil,
                takesNote: Bool = true) {
        self.id = id
        self.toolCallID = toolCallID
        self.kind = kind
        self.requester = requester
        self.toolKind = toolKind
        self.files = files
        self.place = place
        self.link = link
        self.takesNote = takesNote
    }
}

/// `.tool` and `.plan`: allow, allowAndSetMode, deny, and `.tool` also allowForSession. `.questions`: answer, deny.
public enum ApprovalDecision: Sendable, Equatable {
    case allow
    case allowForSession
    /// A tool prompt's switch to another mode, or a plan approved into a mode.
    case allowAndSetMode(String)
    /// A nil message leaves the wording to the engine.
    case deny(message: String?, interrupt: Bool)
    /// Question text to chosen labels; an "Other" answer is its typed text as one element.
    case answer([String: [String]])
}

/// Thrown by `LiveSession.respond` when the request was withdrawn or already answered.
public struct ApprovalNotPending: Error, Equatable {
    public init() {}
}
