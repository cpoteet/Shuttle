import Foundation

// See docs/notes/implementation-notes.md#mac-apps-for-claude
/// Works the apps on this Mac for an agent that can't by itself.
public protocol AppControl: Sendable {
    /// What the agent reads about a step's code.
    var usage: String { get }
    /// Starts nothing.
    func state() async -> AppControlState
    /// Starts nothing either; the first step does.
    func makeSession() -> any AppControlSession
}

public enum AppControlState: Sendable, Equatable {
    case ready
    /// What the user needs first, in a few words.
    case missing(String)
}

public protocol AppControlSession: Sendable {
    /// Steps run one at a time. What goes wrong is in the answer, for the agent to read. Cancelling ends this step only.
    func run(_ step: AppControlStep, ask: @escaping AskForApp) async -> AppControlAnswer
    /// Frees everything once no step runs; what the user allowed for the session stays.
    func rest() async
    /// Frees everything at once; every step answers that it was stopped.
    func stop() async
}

/// Shows the user a card and returns what they chose.
public typealias AskForApp = @Sendable (ApprovalRequest.Kind) async -> ApprovalDecision

public struct AppControlStep: Sendable, Equatable {
    public let title: String
    public let code: String

    public init(title: String, code: String) {
        self.title = title
        self.code = code
    }
}

public struct AppControlAnswer: Sendable, Equatable {
    public enum Part: Sendable, Equatable {
        case text(String)
        case picture(base64: String, mimeType: String)
    }

    public let parts: [Part]
    public let isError: Bool

    public init(parts: [Part], isError: Bool = false) {
        self.parts = parts
        self.isError = isError
    }
}
