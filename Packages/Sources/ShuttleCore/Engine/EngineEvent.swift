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

public enum TurnOutcome: Sendable, Equatable {
    case completed
    case failed(message: String)
    case interrupted
}

public enum MessageDelivery: Sendable, Equatable { case queued, started, completed }

public enum NoticeKind: Sendable, Equatable { case permissionDenied, interrupted, compacted }

public struct TurnUsage: Sendable, Equatable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheCreationTokens: Int
    public let cacheReadTokens: Int
    public let durationMs: Int?
    public let outcome: TurnOutcome

    public init(inputTokens: Int, outputTokens: Int, cacheCreationTokens: Int, cacheReadTokens: Int,
                durationMs: Int?, outcome: TurnOutcome) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.durationMs = durationMs
        self.outcome = outcome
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
    case thinking(id: String, text: String, durationMs: Int?)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    case turnFinished(TurnUsage)
    case taskStarted(TaskSnapshot)
    case taskUpdated(id: String, status: TaskStatus, endedAt: Date?)
    case taskFinished(id: String, status: TaskStatus, outputFile: String?, summary: String?)
    /// Never a partial list. See docs/notes/implementation-notes.md#running-tasks-list-ends-only-listed-rows
    case runningTasks([TaskSnapshot])
    case planUsage([UsageWindow])
    case approvalRequested(ApprovalRequest)
    case approvalWithdrawn(id: String)
    case permissionDenied(toolCallID: String?, toolName: String, message: String)
    case permissionModeChanged(String)
    case modelChanged(String)
    case effortChanged(String)
    case userMessage(id: UUID, delivery: MessageDelivery)
    case catalog(EngineCatalog)
    case fastModeChanged(isOn: Bool, unavailableReason: String?)
    case extraFoldersChanged([URL])
    /// What a local command printed, as its own row.
    case commandOutput(id: String, text: String)
    /// The agent summarized earlier messages to free context.
    case compacted
    case failure(message: String)
    case ended(exitCode: Int32)
}
