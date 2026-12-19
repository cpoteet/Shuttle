import Foundation
import ShuttleCore

public enum ClaudeEngineError: Error, Equatable, LocalizedError {
    case cliMissing
    case sessionNotRunning
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cliMissing: "The claude command line tool was not found. Install Claude Code, then try again."
        case .sessionNotRunning: "Claude is no longer running in this session."
        case .writeFailed(let detail): "The message could not be sent to Claude: \(detail)"
        }
    }
}

/// Runs Claude Code: one long-lived `claude` process per session.
public struct ClaudeEngine: AgentEngine {
    public let descriptor = EngineDescriptor(id: .claude, displayName: "Claude", cliName: "claude")

    private let locator: CLILocator
    private let executableOverride: URL?
    private let extraArguments: [String]
    private let extraEnvironment: [String: String]

    /// - Parameters:
    ///   - executableOverride: run this instead of the located `claude` (tests).
    ///   - extraArguments: appended to the command line (tests).
    ///   - extraEnvironment: merged over the spawn environment; these values win (tests).
    public init(locator: CLILocator = .shared, executableOverride: URL? = nil, extraArguments: [String] = [],
                extraEnvironment: [String: String] = [:]) {
        self.locator = locator
        self.executableOverride = executableOverride
        self.extraArguments = extraArguments
        self.extraEnvironment = extraEnvironment
    }

    public func availability() async -> EngineAvailability {
        if let executableOverride { return .installed(executable: executableOverride) }
        if let found = await locator.locate(descriptor.cliName) { return .installed(executable: found) }
        return .missing(cliName: descriptor.cliName)
    }

    public func open(_ request: SessionRequest) async throws -> any LiveSession {
        guard case .installed(let executable) = await availability() else { throw ClaudeEngineError.cliMissing }
        var environment = await locator.environment()
        environment.merge(extraEnvironment) { _, extra in extra }
        // An empty resume id counts as none, as in `ClaudeArguments`. The CLI's own session
        // ids are lowercase UUIDs.
        let resuming = !(request.resumeSessionID ?? "").isEmpty
        let newSessionID = resuming ? nil : UUID().uuidString.lowercased()
        let arguments = ClaudeArguments.build(request, newSessionID: newSessionID, extra: extraArguments)
        return try ClaudeLiveSession(executable: executable, arguments: arguments, environment: environment,
                                     folder: request.folder)
    }
}
