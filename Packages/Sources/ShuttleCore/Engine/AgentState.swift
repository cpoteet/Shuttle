import Foundation

// See docs/notes/implementation-notes.md#agent-states-and-setup
public enum AgentState: String, Codable, Sendable {
    case notInstalled
    case signedOut
    case ready
    /// The agent couldn't be asked, or its answer not be read.
    case unknown

    public var isShown: Bool { self == .ready || self == .unknown }
}

/// What the user can run to get the agent working.
public struct AgentSetup: Sendable, Equatable {
    public let installCommand: String
    public let signInCommand: String

    public init(installCommand: String, signInCommand: String) {
        self.installCommand = installCommand
        self.signInCommand = signInCommand
    }
}

public struct CLICommand: Sendable, Equatable {
    public let executable: URL
    public let arguments: [String]
    public let environment: [String: String]

    public init(executable: URL, arguments: [String], environment: [String: String]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}
