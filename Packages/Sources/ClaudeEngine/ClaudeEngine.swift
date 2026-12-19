import Foundation
import ShuttleCore

public enum ClaudeEngineError: Error, Equatable, LocalizedError {
    case cliMissing
    case sessionNotRunning
    case writeFailed(String)
    case controlRejected(String)
    case controlTimedOut

    public var errorDescription: String? {
        switch self {
        case .cliMissing: "The claude command line tool was not found. Install Claude Code, then try again."
        case .sessionNotRunning: "Claude is no longer running in this session."
        case .writeFailed(let detail): "The message could not be sent to Claude: \(detail)"
        case .controlRejected(let detail): "Claude did not accept the request: \(detail)"
        case .controlTimedOut: "Claude did not answer the request in time."
        }
    }
}

// See docs/notes/implementation-notes.md#one-process-per-session
public struct ClaudeEngine: AgentEngine {
    public let descriptor = EngineDescriptor(
        id: .claude, displayName: "Claude", cliName: "claude",
        capabilities: EngineCapabilities(
            acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true,
            changesModelInPlace: true, changesEffortInPlace: true,
            permissionModes: [
                PermissionModeOption(id: "default", name: "Ask permissions",
                                     summary: "Asks before edits and commands."),
                PermissionModeOption(id: "acceptEdits", name: "Accept edits",
                                     summary: "Edits files without asking. Asks before other commands."),
                PermissionModeOption(id: "plan", name: "Plan mode",
                                     summary: "Reads and plans. Changes nothing until you approve the plan."),
                PermissionModeOption(id: "auto", name: "Auto",
                                     summary: "Runs most actions without asking. A safety check still stops risky ones."),
            ]))

    private let locator: CLILocator
    private let executableOverride: URL?
    private let extraArguments: [String]
    private let extraEnvironment: [String: String]

    /// The overrides are for tests; `extraEnvironment` wins over the spawn environment.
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
        // See docs/notes/implementation-notes.md#cli-feature-variables
        environment["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"] = "1"
        environment["CLAUDE_CODE_ENABLE_TODO_TOOLS"] = "1"
        environment.merge(extraEnvironment) { _, extra in extra }
        // An empty resume id counts as none, as in `ClaudeArguments`; the CLI's own ids are lowercase.
        let resuming = !(request.resumeSessionID ?? "").isEmpty
        let newSessionID = resuming ? nil : UUID().uuidString.lowercased()
        let arguments = ClaudeArguments.build(request, newSessionID: newSessionID, extra: extraArguments)
        return try ClaudeLiveSession(executable: executable, arguments: arguments, environment: environment,
                                     folder: request.folder)
    }
}
