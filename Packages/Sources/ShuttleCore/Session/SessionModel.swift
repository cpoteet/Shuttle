import Foundation
import Observation

public enum ThreadItem: Sendable, Equatable, Identifiable {
    case user(id: UUID, text: String)
    case assistant(id: String, text: String)
    case tool(id: String, name: String, summary: String, isError: Bool?)
    case notice(id: String, kind: NoticeKind, text: String)

    public var id: String {
        switch self {
        case .user(let id, _): id.uuidString
        case .assistant(let id, _): "assistant-" + id
        case .tool(let id, _, _, _): "tool-" + id
        case .notice(let id, _, _): "notice-" + id
        }
    }
}

public struct TaskItem: Sendable, Equatable, Identifiable {
    public let id: String
    public var kind: TaskKind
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

/// Written only by `apply(_:)` and the methods `SessionController` calls.
@MainActor @Observable
public final class SessionModel {
    public internal(set) var sessionID: String?
    public internal(set) var model: String?
    public internal(set) var permissionMode: String?
    public internal(set) var effort: String?
    public internal(set) var items: [ThreadItem] = []
    public internal(set) var isTurnRunning = false
    public internal(set) var isLive = false
    public internal(set) var tasks: [TaskItem] = []
    public internal(set) var stats = SessionStats()
    public internal(set) var usage: [UsageWindow] = []
    public internal(set) var lastError: String?
    public internal(set) var pendingApprovals: [ApprovalRequest] = []
    public internal(set) var queuedMessageIDs: Set<UUID> = []
    public internal(set) var stoppingTaskIDs: Set<String> = []
    public internal(set) var hasEnded = false
    /// Set by `SessionController`; a bare model never sends.
    public internal(set) var canSend = false

    private let now: @Sendable () -> Date
    // See docs/notes/implementation-notes.md#user-close-is-not-an-error
    @ObservationIgnored private(set) var isUserCloseRequested = false
    // See docs/notes/implementation-notes.md#running-tasks-list-ends-only-listed-rows
    @ObservationIgnored private var listedTaskIDs: Set<String> = []

    /// `now` dates a task's end when the engine did not report one; tests pass a fixed clock.
    public init(now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
    }

    /// `clearsError: false` keeps an error that explains why the session ended.
    public func recordUserMessage(_ text: String, id: UUID, clearsError: Bool = true) {
        if clearsError { lastError = nil }
        items.append(.user(id: id, text: text))
    }

    func seed(model: String?, effort: String?, permissionMode: String?) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
    }

    func removeApproval(id: String) {
        pendingApprovals.removeAll { $0.id == id }
    }

    func noteStopRequested(taskID: String) {
        guard tasks.contains(where: { $0.id == taskID && $0.status == .running }) else { return }
        stoppingTaskIDs.insert(taskID)
    }

    func noteStopFailed(taskID: String) {
        stoppingTaskIDs.remove(taskID)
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
            switch usage.outcome {
            case .completed:
                break
            case .failed(let message):
                lastError = message
            case .interrupted:
                items.append(.notice(id: "interrupted-" + UUID().uuidString, kind: .interrupted, text: "Stopped"))
            }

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

        case .approvalRequested(let request):
            if let index = pendingApprovals.firstIndex(where: { $0.id == request.id }) {
                pendingApprovals[index] = request
            } else {
                pendingApprovals.append(request)
            }

        case .approvalWithdrawn(let id):
            removeApproval(id: id)

        case .permissionDenied(let toolCallID, let toolName, let message):
            let notice = ThreadItem.notice(id: "denied-" + (toolCallID ?? UUID().uuidString), kind: .permissionDenied,
                                           text: "\(toolName) was blocked: \(message)")
            if let index = items.firstIndex(where: { $0.id == notice.id }) {
                items[index] = notice
            } else {
                items.append(notice)
            }

        case .permissionModeChanged(let mode):
            permissionMode = mode

        case .modelChanged(let model):
            self.model = model

        case .effortChanged(let effort):
            self.effort = effort

        case .userMessage(let id, let delivery):
            switch delivery {
            case .queued: queuedMessageIDs.insert(id)
            case .started, .completed: queuedMessageIDs.remove(id)
            }

        case .failure(let message):
            lastError = message

        case .ended(let exitCode):
            if exitCode != 0 && lastError == nil && !isUserCloseRequested {
                lastError = "The agent exited with code \(exitCode)."
            }
            closeOutSession()
        }
        forgetStopsForEndedRows()
    }

    func noteUserCloseRequested() {
        isUserCloseRequested = true
    }

    func applyStreamEndWithoutExit(closedByUser: Bool) {
        if !closedByUser && lastError == nil {
            lastError = "The agent stopped unexpectedly."
        }
        closeOutSession()
    }

    /// Finished rows are left alone.
    private func closeOutSession() {
        for index in tasks.indices where tasks[index].status == .running {
            tasks[index].status = .stopped
            if tasks[index].endedAt == nil { tasks[index].endedAt = now() }
        }
        isTurnRunning = false
        isLive = false
        hasEnded = true
        pendingApprovals = []
        queuedMessageIDs = []
        stoppingTaskIDs = []
    }

    private func forgetStopsForEndedRows() {
        guard !stoppingTaskIDs.isEmpty else { return }
        let running = Set(tasks.filter { $0.status == .running }.map(\.id))
        let kept = stoppingTaskIDs.intersection(running)
        if kept != stoppingTaskIDs { stoppingTaskIDs = kept }
    }

    /// Creates an unknown-kind row for an unseen `id`.
    private func taskIndex(_ id: String) -> Int {
        if let index = tasks.firstIndex(where: { $0.id == id }) { return index }
        tasks.append(TaskItem(id: id, kind: .other, description: "", status: .running))
        return tasks.count - 1
    }

    // See docs/notes/implementation-notes.md#task-status-precedence
    private func apply(status: TaskStatus, endedAt: Date?, to index: Int) {
        let current = tasks[index].status
        let accepted = switch status {
        case .running, .ended: current == .running
        case .completed, .failed, .stopped: true
        }
        if accepted { tasks[index].status = status }
        if let endedAt, accepted || tasks[index].endedAt == nil { tasks[index].endedAt = endedAt }
    }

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
