import Foundation
import Observation

public enum ThreadItem: Sendable, Equatable, Identifiable {
    case user(id: UUID, text: String)
    case assistant(id: String, text: String)
    case tool(id: String, name: String, summary: String, isError: Bool?)

    public var id: String {
        switch self {
        case .user(let id, _): id.uuidString
        case .assistant(let id, _): "assistant-" + id
        case .tool(let id, _, _, _): "tool-" + id
        }
    }
}

public struct TaskItem: Sendable, Equatable, Identifiable {
    public let id: String
    public var kind: TaskKind
    /// The tool call that started the task, when the engine reports it.
    public var toolCallID: String?
    public var description: String
    public var status: TaskStatus
    public var startedAt: Date?
    public var endedAt: Date?
    public var outputFile: String?
    public var summary: String?

    public init(id: String, kind: TaskKind, description: String, status: TaskStatus, toolCallID: String? = nil,
                startedAt: Date? = nil, endedAt: Date? = nil, outputFile: String? = nil, summary: String? = nil) {
        self.id = id
        self.kind = kind
        self.toolCallID = toolCallID
        self.description = description
        self.status = status
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outputFile = outputFile
        self.summary = summary
    }
}

/// Session state built from engine events. `apply(_:)` (with `recordUserMessage(_:)`)
/// is the only writer, apart from `canSend`, which `SessionController` writes; everything
/// else reads.
@MainActor @Observable
public final class SessionModel {
    public internal(set) var sessionID: String?
    public internal(set) var model: String?
    public internal(set) var items: [ThreadItem] = []
    public internal(set) var isTurnRunning = false
    public internal(set) var isLive = false
    public internal(set) var tasks: [TaskItem] = []
    public internal(set) var stats = SessionStats()
    public internal(set) var usage: [UsageWindow] = []
    public internal(set) var lastError: String?
    /// Whether a message sent now can reach the session. Set by `SessionController`
    /// (opening, or open and not ended); a bare model never sends.
    public internal(set) var canSend = false

    private let now: @Sendable () -> Date
    /// Set once the user asked to close the session; an exit code after that is not an error.
    @ObservationIgnored private(set) var isUserCloseRequested = false
    /// Every task id that has appeared in a `runningTasks` list. Only these rows can end by
    /// being absent from a later list: a task that is never listed (a foreground subagent or
    /// command) ends only from its own events or the session's end.
    @ObservationIgnored private var listedTaskIDs: Set<String> = []

    /// - Parameter now: the clock for dates the model fills in itself (a task's
    ///   `endedAt` when the engine did not report one). Tests pass a fixed clock.
    public init(now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
    }

    /// Adds the user's message to the thread. A new message normally clears the last error;
    /// `clearsError: false` keeps it, for a message that can't be delivered because the
    /// session has ended, so the error that explains the end stays visible.
    public func recordUserMessage(_ text: String, clearsError: Bool = true) {
        if clearsError { lastError = nil }
        items.append(.user(id: UUID(), text: text))
    }

    public func apply(_ event: EngineEvent) {
        switch event {
        case .sessionStarted(let id, let model):
            sessionID = id
            if let model { self.model = model }
            isLive = true
            lastError = nil

        case .turnStarted:
            isTurnRunning = true

        case .assistantText(let messageID, let text):
            if let index = items.firstIndex(where: { if case .assistant(let id, _) = $0 { id == messageID } else { false } }) {
                items[index] = .assistant(id: messageID, text: text)
            } else {
                items.append(.assistant(id: messageID, text: text))
            }

        case .toolCall(let id, let name, let summary):
            if let index = items.firstIndex(where: { if case .tool(let existing, _, _, _) = $0 { existing == id } else { false } }),
               case .tool(_, _, _, let isError) = items[index] {
                items[index] = .tool(id: id, name: name, summary: summary, isError: isError)
            } else {
                items.append(.tool(id: id, name: name, summary: summary, isError: nil))
            }

        case .toolResult(let toolCallID, let isError):
            if let index = items.firstIndex(where: { if case .tool(let id, _, _, _) = $0 { id == toolCallID } else { false } }),
               case .tool(let id, let name, let summary, _) = items[index] {
                items[index] = .tool(id: id, name: name, summary: summary, isError: isError)
            }

        case .turnFinished(let usage):
            isTurnRunning = false
            stats.inputTokens += usage.inputTokens
            stats.outputTokens += usage.outputTokens
            stats.cacheCreationTokens += usage.cacheCreationTokens
            stats.cacheReadTokens += usage.cacheReadTokens
            stats.activeMs += usage.durationMs ?? 0

        case .taskStarted(let snapshot):
            merge(snapshot)

        case .taskUpdated(let id, let status, let endedAt):
            let index = taskIndex(id)
            apply(status: status, endedAt: endedAt, to: index)

        case .taskFinished(let id, let status, let outputFile, let summary):
            let index = taskIndex(id)
            apply(status: status, endedAt: nil, to: index)
            if tasks[index].status != .running && tasks[index].endedAt == nil { tasks[index].endedAt = now() }
            if let outputFile { tasks[index].outputFile = outputFile }
            if let summary { tasks[index].summary = summary }

        case .runningTasks(let snapshots):
            let listed = Set(snapshots.map(\.id))
            listedTaskIDs.formUnion(listed)
            for snapshot in snapshots {
                // Finished rows never change because of this event.
                if let row = tasks.first(where: { $0.id == snapshot.id }), row.status != .running { continue }
                merge(snapshot)
            }
            for index in tasks.indices where tasks[index].status == .running && !listed.contains(tasks[index].id)
                && listedTaskIDs.contains(tasks[index].id) {
                tasks[index].status = .ended
                if tasks[index].endedAt == nil { tasks[index].endedAt = now() }
            }

        case .planUsage(let windows):
            usage = windows

        case .failure(let message):
            lastError = message

        case .ended(let exitCode):
            if exitCode != 0 && lastError == nil && !isUserCloseRequested {
                lastError = "The agent exited with code \(exitCode)."
            }
            closeOutSession()
        }
    }

    /// The user asked to close the session (the controller calls this before it closes
    /// the engine session). A non-zero `.ended` after this sets no generic message; a
    /// `.failure` event still sets `lastError`.
    func noteUserCloseRequested() {
        isUserCloseRequested = true
    }

    /// The event stream finished without an `.ended` event (the controller calls this).
    /// Closes out the session like `.ended`, without inventing an exit code. A close the
    /// user asked for is not an error; any other such end is, unless one is already shown.
    func applyStreamEndWithoutExit(closedByUser: Bool) {
        if !closedByUser && lastError == nil {
            lastError = "The agent stopped unexpectedly."
        }
        closeOutSession()
    }

    /// Running work is stopped, the turn is over and the session is no longer live.
    /// Finished rows (completed, failed, stopped, ended) are left alone.
    private func closeOutSession() {
        for index in tasks.indices where tasks[index].status == .running {
            tasks[index].status = .stopped
            if tasks[index].endedAt == nil { tasks[index].endedAt = now() }
        }
        isTurnRunning = false
        isLive = false
    }

    /// Index of the row for `id`, creating an unknown-kind row if it has not been seen.
    private func taskIndex(_ id: String) -> Int {
        if let index = tasks.firstIndex(where: { $0.id == id }) { return index }
        tasks.append(TaskItem(id: id, kind: .other, description: "", status: .running))
        return tasks.count - 1
    }

    /// Sets a status by these rules: `.running` never replaces a status that is not
    /// running; `.ended` (outcome unknown) replaces only `.running`; a reported outcome
    /// (completed, failed, stopped) replaces anything. A rejected change keeps the row's
    /// `endedAt` unless it has none yet.
    private func apply(status: TaskStatus, endedAt: Date?, to index: Int) {
        let current = tasks[index].status
        let accepted = switch status {
        case .running, .ended: current == .running
        case .completed, .failed, .stopped: true
        }
        if accepted { tasks[index].status = status }
        if let endedAt, accepted || tasks[index].endedAt == nil { tasks[index].endedAt = endedAt }
    }

    /// Adds a running row for a snapshot, or updates the descriptive fields of the existing one.
    private func merge(_ snapshot: TaskSnapshot) {
        if let index = tasks.firstIndex(where: { $0.id == snapshot.id }) {
            // `.other` can mean "task_type unreadable"; it never downgrades a known kind.
            if snapshot.kind != .other { tasks[index].kind = snapshot.kind }
            if !snapshot.description.isEmpty { tasks[index].description = snapshot.description }
            if let toolCallID = snapshot.toolCallID { tasks[index].toolCallID = toolCallID }
            if let startedAt = snapshot.startedAt { tasks[index].startedAt = startedAt }
        } else {
            tasks.append(TaskItem(id: snapshot.id, kind: snapshot.kind, description: snapshot.description,
                                  status: .running, toolCallID: snapshot.toolCallID, startedAt: snapshot.startedAt))
        }
    }
}
