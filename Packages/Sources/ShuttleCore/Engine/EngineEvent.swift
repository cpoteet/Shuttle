import Foundation

public enum TurnOrigin: Sendable, Equatable { case user, agent }

public enum TaskKind: String, Sendable, Equatable, Codable { case command, subagent, other }

/// `ended` means the task finished but its outcome was not reported.
public enum TaskStatus: String, Sendable, Equatable, Codable { case running, completed, failed, stopped, ended }

public struct TaskSnapshot: Sendable, Equatable {
    public let id: String
    public let kind: TaskKind
    public let description: String
    public let toolCallID: String?
    public let startedAt: Date?
    public let isBackground: Bool
    /// False when the engine has no way to stop this task on its own.
    public let canStop: Bool
    /// The model a subagent runs, by the id its agent reports.
    public let model: String?

    public init(id: String, kind: TaskKind, description: String, toolCallID: String?, startedAt: Date?,
                isBackground: Bool = true, canStop: Bool = true, model: String? = nil) {
        self.id = id
        self.kind = kind
        self.description = description
        self.toolCallID = toolCallID
        self.startedAt = startedAt
        self.isBackground = isBackground
        self.canStop = canStop
        self.model = model
    }
}

/// A plain-text log Shuttle tails itself, or a transcript only the engine can read: a file, or the agent's own id.
public enum TaskOutput: Sendable, Equatable, Codable {
    case log(URL)
    case transcript(URL)
    case conversation(String)
}

/// A nil field leaves the row's value alone.
public struct TaskProgress: Sendable, Equatable {
    public let id: String
    public let activity: String?
    public let output: TaskOutput?
    public let model: String?

    public init(id: String, activity: String?, output: TaskOutput?, model: String? = nil) {
        self.id = id
        self.activity = activity
        self.output = output
        self.model = model
    }
}

/// A turn the agent will start by itself, if its process still runs then.
public struct ScheduledRun: Sendable, Equatable {
    public let id: String
    public let at: Date
    /// False when the agent forgets it once its process ends.
    public let survivesRestart: Bool

    public init(id: String, at: Date, survivesRestart: Bool) {
        self.id = id
        self.at = at
        self.survivesRestart = survivesRestart
    }
}

public enum TurnOutcome: Sendable, Equatable {
    case completed
    case failed(message: String)
    case interrupted
}

public enum MessageDelivery: Sendable, Equatable {
    case queued, started, completed
    /// Shuttle sent it for another session: its turn is the agent's.
    case startedForAgent
}

public enum NoticeKind: Sendable, Equatable {
    case permissionDenied, interrupted, compacted
    /// A request was answered with a no that nobody was asked about.
    case refused
    /// `canAllow`: the user can still allow it, through `LiveSession.respond` with the notice's id.
    case reviewBlocked(canAllow: Bool)
    case toolServer, modelSwitched, warning
    /// The agent's own names for the servers.
    case serversNeedSignIn([String])
}

public struct TurnUsage: Sendable, Equatable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheCreationTokens: Int
    public let cacheReadTokens: Int
    public let durationMs: Int?
    public let outcome: TurnOutcome
    /// False when the engine could not read the turn's token counts.
    public let tokensKnown: Bool

    public init(inputTokens: Int, outputTokens: Int, cacheCreationTokens: Int, cacheReadTokens: Int,
                durationMs: Int?, outcome: TurnOutcome, tokensKnown: Bool = true) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.durationMs = durationMs
        self.outcome = outcome
        self.tokensKnown = tokensKnown
    }
}

// See docs/notes/implementation-notes.md#context-usage
public struct ContextUsage: Sendable, Equatable, Codable {
    public let usedTokens: Int
    public let windowTokens: Int
    /// Where the agent compacts on its own; nil when it doesn't or doesn't say.
    public let autoCompactTokens: Int?
    /// nil when the agent reports totals only.
    public let breakdown: ContextBreakdown?
    /// Read without a session, from an agent that gives the breakdown once one runs.
    public let breakdownNeedsSession: Bool

    public init(usedTokens: Int, windowTokens: Int, autoCompactTokens: Int? = nil,
                breakdown: ContextBreakdown? = nil, breakdownNeedsSession: Bool = false) {
        self.usedTokens = usedTokens
        self.windowTokens = windowTokens
        self.autoCompactTokens = autoCompactTokens
        self.breakdown = breakdown
        self.breakdownNeedsSession = breakdownNeedsSession
    }

    public var fraction: Double {
        guard windowTokens > 0 else { return 0 }
        return min(max(Double(usedTokens) / Double(windowTokens), 0), 1)
    }
}

public struct ContextBreakdown: Sendable, Equatable, Codable {
    public struct Category: Sendable, Equatable, Codable, Identifiable {
        /// `deferred` is loaded only when needed; `buffer` is held back for compacting.
        public enum Kind: String, Sendable, Equatable, Codable { case used, deferred, buffer, free }

        public let id: String
        public let name: String
        public let tokens: Int
        public let kind: Kind

        public init(id: String, name: String, tokens: Int, kind: Kind) {
            self.id = id
            self.name = name
            self.tokens = tokens
            self.kind = kind
        }
    }

    public struct ItemList: Sendable, Equatable, Codable, Identifiable {
        public let id: String
        public let title: String
        public let items: [Item]

        public init(id: String, title: String, items: [Item]) {
            self.id = id
            self.title = title
            self.items = items
        }
    }

    public struct Item: Sendable, Equatable, Codable {
        public let name: String
        public let detail: String?
        public let tokens: Int

        public init(name: String, detail: String?, tokens: Int) {
            self.name = name
            self.detail = detail
            self.tokens = tokens
        }
    }

    public let categories: [Category]
    public let lists: [ItemList]

    public init(categories: [Category], lists: [ItemList]) {
        self.categories = categories
        self.lists = lists
    }
}

public enum UsageSeverity: String, Sendable, Equatable, Codable { case normal, warning, critical }

/// `key` identifies the window across readings; `title` is what the panel shows.
public struct UsageWindow: Sendable, Equatable, Codable {
    public let key: String
    public let title: String
    public let fraction: Double
    public let resetsAt: Date?
    public let severity: UsageSeverity

    public init(key: String, title: String, fraction: Double, resetsAt: Date?, severity: UsageSeverity) {
        self.key = key
        self.title = title
        self.fraction = fraction
        self.resetsAt = resetsAt
        self.severity = severity
    }
}

/// `isComplete` is false for a reading that may lack some of the plan's windows.
public struct PlanUsage: Sendable, Equatable, Codable {
    public let planName: String?
    public let windows: [UsageWindow]
    public let readAt: Date
    public let isComplete: Bool

    public init(planName: String?, windows: [UsageWindow], readAt: Date, isComplete: Bool) {
        self.planName = planName
        self.windows = windows
        self.readAt = readAt
        self.isComplete = isComplete
    }

    // See docs/notes/implementation-notes.md#plan-usage
    public func merged(onto older: PlanUsage?) -> PlanUsage {
        guard let older, !isComplete else { return self }
        let fresh = Dictionary(windows.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
        let olderKeys = Set(older.windows.map(\.key))
        let kept = older.windows.map { fresh[$0.key] ?? $0 }
        let added = windows.filter { !olderKeys.contains($0.key) }
        return PlanUsage(planName: planName ?? older.planName, windows: kept + added,
                         readAt: windows.isEmpty ? older.readAt : readAt, isComplete: older.isComplete)
    }
}

public enum ChecklistStatus: Sendable, Equatable, Codable {
    case pending, active, done
    case other(String)
}

public struct ChecklistItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    /// Shown instead of `title` while the step is active.
    public let activeTitle: String?
    public let status: ChecklistStatus
    public let owner: String?
    public let blockedBy: [String]

    public init(id: String, title: String, activeTitle: String?, status: ChecklistStatus, owner: String?,
                blockedBy: [String]) {
        self.id = id
        self.title = title
        self.activeTitle = activeTitle
        self.status = status
        self.owner = owner
        self.blockedBy = blockedBy
    }
}

public struct Checklist: Sendable, Equatable {
    public let items: [ChecklistItem]
    public let updatedAt: Date?

    public init(items: [ChecklistItem], updatedAt: Date?) {
        self.items = items
        self.updatedAt = updatedAt
    }
}

public enum EngineEvent: Sendable, Equatable {
    case sessionStarted(id: String, model: String?)
    case turnStarted(TurnOrigin)
    case assistantText(messageID: String, text: String)
    case thinking(id: String, text: String, durationMs: Int?)
    case toolCall(ToolCall)
    case toolResult(ToolResult)
    /// After the command's result, when the engine finds its changes on its own.
    case commandChanges(toolCallID: String, files: [FileChange])
    /// What a subagent's command did, under the call that started the subagent; it can come after the turn.
    case gitActions(toolCallID: String, [GitAction])
    /// The agent's own words for the work that ended with this call.
    case workTitle(toolCallID: String, String)
    case turnFinished(TurnUsage)
    case taskStarted(TaskSnapshot)
    case taskUpdated(id: String, status: TaskStatus, endedAt: Date?)
    case taskFinished(id: String, status: TaskStatus, outputFile: String?, summary: String?)
    /// Changes only a row the model already has.
    case taskProgress(TaskProgress)
    /// Never a partial list. See docs/notes/implementation-notes.md#running-tasks-list-ends-only-listed-rows
    case runningTasks([TaskSnapshot])
    /// All of them; an empty list says that none is left.
    case scheduledRuns([ScheduledRun])
    case planUsage(PlanUsage)
    case contextUsage(ContextUsage)
    /// The whole checklist as it stands; an empty one is still a checklist.
    case checklist(Checklist)
    case approvalRequested(ApprovalRequest)
    case approvalWithdrawn(id: String)
    /// `requester`: the subagent whose call it was; nil for the session's own agent.
    case permissionDenied(toolCallID: String?, toolName: String, message: String, requester: String? = nil)
    /// A line of the engine's own words; one with an id already shown replaces it.
    case notice(id: String, kind: NoticeKind, text: String)
    case permissionModeChanged(String)
    case modelChanged(String)
    case effortChanged(String)
    case userMessage(id: UUID, delivery: MessageDelivery)
    case catalog(EngineCatalog)
    case fastModeChanged(isOn: Bool, unavailableReason: String?)
    case extraFoldersChanged([URL])
    /// The agent moved into this worktree of the session's repository; nil when it is back in the session's folder.
    case worktreeChanged(URL?)
    /// What a local command printed, as its own row.
    case commandOutput(id: String, text: String)
    /// The agent summarized earlier messages to free context.
    case compacted
    /// About another session. It comes before the turn it begins, and takes the place of its tool call.
    case sessionLine(SessionLine)
    case familyRequested(FamilyRequest)
    case familyRequestWithdrawn(id: String)
    case failure(message: String)
    case ended(exitCode: Int32)
}
