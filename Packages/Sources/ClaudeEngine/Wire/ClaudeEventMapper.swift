import Foundation
import ShuttleCore

/// Turns decoded CLI lines into `EngineEvent`s and tracks whether a turn is open.
struct ClaudeEventMapper {
    private var turnOpen = false
    private var sessionAnnounced = false
    /// Which message a content block belongs to. Real and synthetic keys are separate cases,
    /// so a real `message.id` can never share a count with an id-less line.
    private enum MessageKey: Hashable {
        case real(String)
        case anonymous(Int)
    }

    /// Content blocks seen so far per assistant message; the CLI sends one block per line.
    private var blocksSeen: [MessageKey: Int] = [:]
    /// Assistant lines seen without a `message.id`. Never reset, so each such line gets an id
    /// no other line in this session has (the session model updates rows by id).
    private var anonymousLines = 0

    /// Call when a user message is written to the CLI. A message sent mid-turn is queued by the
    /// CLI and does not open a new turn.
    mutating func userMessageSent() -> [EngineEvent] {
        guard !turnOpen else { return [] }
        turnOpen = true
        return [.turnStarted(.user)]
    }

    /// Lines that cannot be decoded, or that Shuttle does not use, produce no events.
    mutating func map(line: Data) -> [EngineEvent] {
        guard let wire = ClaudeWireEvent.decode(line) else { return [] }
        switch wire {
        case let .systemInit(sessionID, model):
            guard !sessionAnnounced, let sessionID else { return [] }
            sessionAnnounced = true
            return [.sessionStarted(id: sessionID, model: model)]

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
            turnOpen = false
            blocksSeen.removeAll()
            let usage = result.usage
            let finished = EngineEvent.turnFinished(TurnUsage(
                inputTokens: usage.input_tokens ?? 0,
                outputTokens: usage.output_tokens ?? 0,
                cacheCreationTokens: usage.cache_creation_input_tokens ?? 0,
                cacheReadTokens: usage.cache_read_input_tokens ?? 0,
                durationMs: result.duration_ms.flatMap { Int(exactly: $0.rounded()) },
                isError: result.is_error))
            // A failed turn says why before it closes.
            return result.is_error ? [.failure(message: Self.failureMessage(result)), finished] : [finished]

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
        }
    }

    // MARK: - Helpers

    /// A real id gives `<id>#<block>`, which always ends in `#` and digits. A synthetic one gives
    /// `<block>#anon-<n>`, which never does, so the two can't produce the same row id.
    private static func messageID(_ key: MessageKey, block: Int) -> String {
        switch key {
        case .real(let id): "\(id)#\(block)"
        case .anonymous(let line): "\(block)#anon-\(line)"
        }
    }

    private static func date(milliseconds: Double) -> Date { Date(timeIntervalSince1970: milliseconds / 1000) }
    private static func seconds(_ value: Double) -> Date { Date(timeIntervalSince1970: value) }

    /// The CLI's error text when it sent one, else a sentence naming the error subtype.
    private static func failureMessage(_ result: WireResult) -> String {
        if let text = result.result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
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

    private static func summary(name: String, input: JSONValue?) -> String {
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
