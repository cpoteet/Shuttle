import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#turn-tracking
struct ClaudeEventMapper {
    private var turnOpen = false
    private var sessionAnnounced = false
    // See docs/notes/implementation-notes.md#message-ids-for-split-assistant-lines
    private enum MessageKey: Hashable {
        case real(String)
        case anonymous(Int)
    }

    private var blocksSeen: [MessageKey: Int] = [:]
    /// Never reset, so each id-less line gets an id no other line in this session has.
    private var anonymousLines = 0

    private var interruptSent = false
    private var sentMessageIDs: Set<String> = []
    private var pendingPrompts: [String: ClaudeApprovals.Pending] = [:]

    /// `id` is the lowercase uuid written with the message.
    mutating func userMessageSent(id: String) -> [EngineEvent] {
        sentMessageIDs.insert(id)
        return openUserTurn()
    }

    mutating func noteInterruptSent() {
        if turnOpen { interruptSent = true }
    }

    /// nil when the request is not pending; a reply is built at most once per request.
    mutating func reply(to requestID: String, with decision: ApprovalDecision) -> Data? {
        guard let pending = pendingPrompts.removeValue(forKey: requestID) else { return nil }
        return ClaudeApprovals.replyLine(requestID: requestID, pending: pending, decision: decision)
    }

    mutating func map(line: Data) -> [EngineEvent] {
        guard let wire = ClaudeWireEvent.decode(line) else { return [] }
        return map(wire)
    }

    mutating func map(_ wire: ClaudeWireEvent) -> [EngineEvent] {
        switch wire {
        case let .systemInit(sessionID, model, mode):
            guard !sessionAnnounced, let sessionID else { return [] }
            sessionAnnounced = true
            return [.sessionStarted(id: sessionID, model: model)] + (mode.map { [.permissionModeChanged($0)] } ?? [])

        case let .status(mode):
            return [.permissionModeChanged(mode)]

        case let .permissionDenied(toolUseID, toolName, message):
            return [.permissionDenied(toolCallID: toolUseID, toolName: toolName, message: message)]

        case let .permissionPrompt(prompt):
            let (request, pending) = ClaudeApprovals.request(from: prompt, summary: Self.summary(name:input:))
            pendingPrompts[request.id] = pending
            return [.approvalRequested(request)]

        case let .promptWithdrawn(requestID):
            guard pendingPrompts.removeValue(forKey: requestID) != nil else { return [] }
            return [.approvalWithdrawn(id: requestID)]

        case let .commandLifecycle(commandID, state):
            return lifecycle(commandID.lowercased(), state: state)

        case let .assistant(message):
            var events: [EngineEvent] = []
            if !turnOpen {
                turnOpen = true
                events.append(.turnStarted(.agent))
            }
            let key: MessageKey
            if let id = message.id, !id.isEmpty {
                key = .real(id)
            } else {
                anonymousLines += 1
                key = .anonymous(anonymousLines)
            }
            for block in message.content {
                let index = blocksSeen[key, default: 0]
                blocksSeen[key] = index + 1
                switch block.type {
                case "text":
                    if let text = block.text, !text.isEmpty {
                        events.append(.assistantText(messageID: Self.messageID(key, block: index), text: text))
                    }
                case "tool_use":
                    if let id = block.id, let name = block.name {
                        events.append(.toolCall(id: id, name: name, summary: Self.summary(name: name, input: block.input)))
                    }
                default:
                    break
                }
            }
            return events

        case let .user(results):
            return results.map { .toolResult(toolCallID: $0.toolUseID, isError: $0.isError) }

        case let .result(result):
            let outcome = Self.outcome(result, interruptSent: interruptSent)
            turnOpen = false
            interruptSent = false
            blocksSeen.removeAll()
            let usage = result.usage
            return [.turnFinished(TurnUsage(
                inputTokens: usage.input_tokens ?? 0,
                outputTokens: usage.output_tokens ?? 0,
                cacheCreationTokens: usage.cache_creation_input_tokens ?? 0,
                cacheReadTokens: usage.cache_read_input_tokens ?? 0,
                durationMs: result.duration_ms.flatMap { Int(exactly: $0.rounded()) },
                outcome: outcome))]

        case let .taskStarted(task):
            return [.taskStarted(TaskSnapshot(
                id: task.task_id, kind: Self.kind(task.task_type), description: task.description ?? "",
                toolCallID: task.tool_use_id, startedAt: task.start_time.map(Self.date) ?? task.written_at))]

        case let .backgroundTasksChanged(tasks):
            return [.runningTasks(tasks.map {
                TaskSnapshot(id: $0.task_id, kind: Self.kind($0.task_type), description: $0.description ?? "",
                             toolCallID: nil, startedAt: $0.start_time.map(Self.date))
            })]

        case let .taskUpdated(update):
            guard let status = update.patch?.status else { return [] }
            return [.taskUpdated(id: update.task_id, status: Self.status(status),
                                 endedAt: update.patch?.end_time.map(Self.date))]

        case let .taskNotification(note):
            return [.taskFinished(id: note.task_id, status: Self.status(note.status), outputFile: note.output_file,
                                  summary: note.summary)]

        case let .rateLimit(windows):
            guard !windows.isEmpty else { return [] }
            return [.planUsage(windows.map {
                UsageWindow(name: $0.name, fraction: $0.utilization, resetsAt: $0.resetsAt.map(Self.seconds))
            })]

        case .controlResponse:
            return []
        }
    }

    // MARK: - Turns

    private mutating func openUserTurn() -> [EngineEvent] {
        guard !turnOpen else { return [] }
        turnOpen = true
        return [.turnStarted(.user)]
    }

    private mutating func lifecycle(_ commandID: String, state: String) -> [EngineEvent] {
        guard sentMessageIDs.contains(commandID), let id = UUID(uuidString: commandID) else { return [] }
        switch state {
        case "queued":
            return [.userMessage(id: id, delivery: .queued)]
        case "started":
            return openUserTurn() + [.userMessage(id: id, delivery: .started)]
        case "completed", "cancelled":
            sentMessageIDs.remove(commandID)
            return [.userMessage(id: id, delivery: .completed)]
        default:
            return []
        }
    }

    private static func outcome(_ result: WireResult, interruptSent: Bool) -> TurnOutcome {
        guard result.is_error else { return .completed }
        if interruptSent || result.terminal_reason?.hasPrefix("aborted") == true { return .interrupted }
        return .failed(message: failureMessage(result))
    }

    // MARK: - Helpers

    /// `<id>#<block>` always ends in `#` and digits; `<block>#anon-<n>` never does.
    private static func messageID(_ key: MessageKey, block: Int) -> String {
        switch key {
        case .real(let id): "\(id)#\(block)"
        case .anonymous(let line): "\(block)#anon-\(line)"
        }
    }

    private static func date(milliseconds: Double) -> Date { Date(timeIntervalSince1970: milliseconds / 1000) }
    private static func seconds(_ value: Double) -> Date { Date(timeIntervalSince1970: value) }

    private static func failureMessage(_ result: WireResult) -> String {
        if let text = result.result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        let errors = (result.errors ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("[ede_diagnostic]") }
        if !errors.isEmpty { return errors.joined(separator: "\n") }
        if let subtype = result.subtype, !subtype.isEmpty, subtype != "success" {
            return "The turn ended with an error (\(subtype))."
        }
        return "The turn ended with an error."
    }

    private static func kind(_ taskType: String?) -> TaskKind {
        switch taskType {
        case "local_bash": .command
        case "local_agent": .subagent
        default: .other
        }
    }

    private static func status(_ raw: String?) -> TaskStatus {
        switch raw {
        case "running": .running
        case "completed": .completed
        case "failed": .failed
        case "killed", "stopped": .stopped
        default: .ended
        }
    }

    static func summary(name: String, input: JSONValue?) -> String {
        let key: String? = switch name {
        case "Bash": "command"
        case "Read", "Edit", "Write": "file_path"
        case "Agent", "Task": "description"
        default: nil
        }
        if let key, let value = input?[key]?.stringValue, !value.isEmpty { return value }
        return name
    }
}
