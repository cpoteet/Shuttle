import Foundation

public enum TurnOrigin: Sendable, Equatable { case user, agent }

public enum TaskKind: Sendable, Equatable { case command, subagent, other }

/// `ended` means the task finished but its outcome was not reported.
public enum TaskStatus: Sendable, Equatable { case running, completed, failed, stopped, ended }

public struct TaskSnapshot: Sendable, Equatable {
    public let id: String
    public let kind: TaskKind
    public let description: String
    public let toolCallID: String?
    public let startedAt: Date?

    public init(id: String, kind: TaskKind, description: String, toolCallID: String?, startedAt: Date?) {
        self.id = id
        self.kind = kind
        self.description = description
        self.toolCallID = toolCallID
        self.startedAt = startedAt
    }
}

public struct TurnUsage: Sendable, Equatable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheCreationTokens: Int
    public let cacheReadTokens: Int
    public let durationMs: Int?
    public let isError: Bool

    public init(inputTokens: Int, outputTokens: Int, cacheCreationTokens: Int, cacheReadTokens: Int,
                durationMs: Int?, isError: Bool) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.durationMs = durationMs
        self.isError = isError
    }
}

/// `name` is the wire key, for example `five_hour` or `seven_day`.
public struct UsageWindow: Sendable, Equatable {
    public let name: String
    public let fraction: Double
    public let resetsAt: Date?

    public init(name: String, fraction: Double, resetsAt: Date?) {
        self.name = name
        self.fraction = fraction
        self.resetsAt = resetsAt
    }
}

public enum EngineEvent: Sendable, Equatable {
    case sessionStarted(id: String, model: String?)
    case turnStarted(TurnOrigin)
    case assistantText(messageID: String, text: String)
    case toolCall(id: String, name: String, summary: String)
    case toolResult(toolCallID: String, isError: Bool)
    case turnFinished(TurnUsage)
    case taskStarted(TaskSnapshot)
    case taskUpdated(id: String, status: TaskStatus, endedAt: Date?)
    case taskFinished(id: String, status: TaskStatus, outputFile: String?, summary: String?)
    /// The complete set of listed tasks running now. A running row that appeared in an
    /// earlier list and is absent from this one has ended (outcome unknown: `.ended`), so an
    /// engine must not send a partial list. Tasks an engine never lists (for example
    /// foreground subagents and commands) are not ended by a list; they end from their own
    /// `taskUpdated`/`taskFinished` or when the session ends.
    case runningTasks([TaskSnapshot])
    case planUsage([UsageWindow])
    case failure(message: String)
    case ended(exitCode: Int32)
}
