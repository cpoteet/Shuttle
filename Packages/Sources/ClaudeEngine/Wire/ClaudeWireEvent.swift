import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#lenient-decoding
enum ClaudeWireEvent {
    case systemInit(WireInit)
    /// The session's full command list, sent when the CLI's commands or skills change.
    case commandsChanged(JSONValue)
    case status(permissionMode: String)
    case permissionDenied(toolUseID: String?, toolName: String, message: String)
    case taskStarted(WireTaskStarted)
    case taskUpdated(WireTaskUpdated)
    case taskNotification(WireTaskNotification)
    case taskProgress(WireTaskProgress)
    case backgroundTasksChanged([WireTask])
    case assistant(WireAssistantMessage, thinkingDurationMs: Int?)
    /// A local command's output, which the CLI sends as an assistant line of its own.
    case commandOutput(id: String, text: String)
    case streamEvent(WireStreamEvent)
    case user(WireToolResults)
    /// A subagent's own tool calls (id to tool name) and tool results; nothing else of its lines is kept.
    case subagentTools(calls: [String: String], resultIDs: [String])
    case result(WireResult)
    case rateLimit([WireRateLimitWindow], writtenAt: Date?)
    case controlResponse(requestID: String, reply: ClaudeControlReply)
    case permissionPrompt(WirePermissionPrompt)
    case promptWithdrawn(requestID: String)
    case commandLifecycle(commandID: String, state: String)
    case compactBoundary

    /// Returns nil for lines that are not JSON, not an object, or not a type Shuttle uses.
    static func decode(_ line: Data) -> ClaudeWireEvent? {
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(Head.self, from: line) else { return nil }
        switch head.type {
        case "system":
            switch head.subtype {
            case "init":
                return .systemInit((try? decoder.decode(WireInit.self, from: line)) ?? WireInit())
            case "status":
                return (try? decoder.decode(WireStatus.self, from: line))?.permissionMode.map {
                    .status(permissionMode: $0)
                }
            case "permission_denied":
                return (try? decoder.decode(WirePermissionDenied.self, from: line)).map {
                    .permissionDenied(toolUseID: $0.tool_use_id, toolName: $0.tool_name, message: $0.message ?? "")
                }
            case "compact_boundary": return .compactBoundary
            case "commands_changed":
                return (try? decoder.decode(WireCommandsChanged.self, from: line))?.commands.map { .commandsChanged($0) }
            case "task_started": return (try? decoder.decode(WireTaskStarted.self, from: line)).map { .taskStarted($0) }
            case "task_updated": return (try? decoder.decode(WireTaskUpdated.self, from: line)).map { .taskUpdated($0) }
            case "task_notification":
                return (try? decoder.decode(WireTaskNotification.self, from: line)).map { .taskNotification($0) }
            case "task_progress":
                return (try? decoder.decode(WireTaskProgress.self, from: line)).map { .taskProgress($0) }
            case "background_tasks_changed":
                // See docs/notes/implementation-notes.md#a-list-with-no-readable-task-is-skipped
                guard let tasks = (try? decoder.decode(WireBackgroundTasks.self, from: line))?.tasks else { return nil }
                return .backgroundTasksChanged(tasks)
            default: return nil
            }
        case "assistant":
            if SubagentMarker.marks(line, decoder) { return subagentCalls(line, decoder) }
            guard let wire = try? decoder.decode(WireAssistantLine.self, from: line) else { return nil }
            if let output = wire.commandOutput { return .commandOutput(id: output.id, text: output.text) }
            return .assistant(wire.message, thinkingDurationMs: wire.thinking_duration_ms)
        case "stream_event":
            guard !SubagentMarker.marks(line, decoder) else { return nil }
            return WireStreamEvent.decode(line, decoder).map { .streamEvent($0) }
        case "user":
            if SubagentMarker.marks(line, decoder) { return subagentResults(line, decoder) }
            guard !ReplayMarker.marks(line, decoder) else { return nil }
            guard let wire = try? decoder.decode(WireUserLine.self, from: line) else { return nil }
            return .user(WireToolResults(
                results: wire.message.content.compactMap { $0.type == "tool_result" ? $0.toolResult : nil },
                toolUseResult: wire.tool_use_result, meta: wire.tool_result_meta,
                permissionDecision: wire.permissionDecision))
        case "result":
            // Every result closes the turn, whatever its fields hold.
            return .result((try? decoder.decode(WireResult.self, from: line)) ?? WireResult())
        case "rate_limit_event":
            guard let wire = try? decoder.decode(WireRateLimitLine.self, from: line) else { return nil }
            return .rateLimit(wire.rate_limit_info.unifiedWindows
                .compactMap { name, window in
                    // A window without a readable utilization is skipped; the others still show.
                    window.value?.utilization.map {
                        WireRateLimitWindow(name: name, utilization: $0, resetsAt: window.value?.resetsAt,
                                            status: window.value?.status)
                    }
                }
                .sorted { $0.name < $1.name }, writtenAt: wire.written_at)
        case "control_response":
            return (try? decoder.decode(WireControlResponse.self, from: line))
                .map { .controlResponse(requestID: $0.requestID, reply: $0.reply) }
        case "control_request":
            let head = try? decoder.decode(WireControlRequestHead.self, from: line)
            guard head?.request.subtype == "can_use_tool" else { return nil }
            return (try? decoder.decode(WirePermissionPrompt.self, from: line)).map { .permissionPrompt($0) }
        case "control_cancel_request":
            return (try? decoder.decode(WireCancelRequest.self, from: line)).map {
                .promptWithdrawn(requestID: $0.request_id)
            }
        case "command_lifecycle":
            return (try? decoder.decode(WireCommandLifecycle.self, from: line))
                .map { .commandLifecycle(commandID: $0.command_uuid, state: $0.state) }
        default:
            return nil
        }
    }

    private static func subagentCalls(_ line: Data, _ decoder: JSONDecoder) -> ClaudeWireEvent? {
        guard let wire = try? decoder.decode(WireAssistantLine.self, from: line) else { return nil }
        var calls: [String: String] = [:]
        for block in wire.message.content where block.type == "tool_use" {
            if let id = block.id, let name = block.name { calls[id] = name }
        }
        return calls.isEmpty ? nil : .subagentTools(calls: calls, resultIDs: [])
    }

    private static func subagentResults(_ line: Data, _ decoder: JSONDecoder) -> ClaudeWireEvent? {
        guard let wire = try? decoder.decode(WireUserLine.self, from: line) else { return nil }
        let ids = wire.message.content.compactMap { $0.type == "tool_result" ? $0.tool_use_id : nil }
        return ids.isEmpty ? nil : .subagentTools(calls: [:], resultIDs: ids)
    }
}

// MARK: - Lenient decoding

/// nil when `Value` does not decode, so one bad element does not fail the whole collection.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) {
        value = try? Value(from: decoder)
    }
}

extension KeyedDecodingContainer {
    /// The value at `key`, or nil when it is missing, null or of another type.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        try? decode(T.self, forKey: key)
    }

    /// The elements that decode and the array's full length; nil when there is no array at `key`.
    func lossyArray<T: Decodable>(of type: T.Type, forKey key: Key) -> (elements: [T], count: Int)? {
        guard let all = try? decode([Lenient<T>].self, forKey: key) else { return nil }
        return (all.compactMap(\.value), all.count)
    }
}

// MARK: - Wire payloads (field names follow the CLI's JSON)

private struct Head: Decodable {
    let type: String
    let subtype: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        subtype = container.lenient(String.self, forKey: .subtype)
    }
    enum CodingKeys: String, CodingKey { case type, subtype }
}

// See docs/notes/implementation-notes.md#subagent-lines-are-skipped
private struct SubagentMarker: Decodable {
    let hasParent: Bool
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasParent = container.contains(.parent_tool_use_id)
            && !((try? container.decodeNil(forKey: .parent_tool_use_id)) ?? true)
    }
    enum CodingKeys: String, CodingKey { case parent_tool_use_id }

    static func marks(_ line: Data, _ decoder: JSONDecoder) -> Bool {
        (try? decoder.decode(SubagentMarker.self, from: line))?.hasParent ?? false
    }
}

/// The CLI's replay of a local command's output (`isReplay: true`) is not a user message.
private struct ReplayMarker: Decodable {
    let isReplay: Bool
    init(from decoder: Decoder) throws {
        isReplay = try decoder.container(keyedBy: CodingKeys.self).lenient(Bool.self, forKey: .isReplay) ?? false
    }
    enum CodingKeys: String, CodingKey { case isReplay }

    static func marks(_ line: Data, _ decoder: JSONDecoder) -> Bool {
        (try? decoder.decode(ReplayMarker.self, from: line))?.isReplay ?? false
    }
}

/// Each field is nil when missing or unreadable.
struct WireInit: Decodable {
    var session_id: String?
    var model: String?
    var permissionMode: String?
    var fast_mode_state: String?
    var fast_mode_disabled_reason: String?
    var additional_directories: [String]?
    var slash_commands: [String]?
    var claude_code_version: String?
    init() {}
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session_id = container.lenient(String.self, forKey: .session_id)
        model = container.lenient(String.self, forKey: .model)
        permissionMode = container.lenient(String.self, forKey: .permissionMode)
        fast_mode_state = container.lenient(String.self, forKey: .fast_mode_state)
        fast_mode_disabled_reason = container.lenient(String.self, forKey: .fast_mode_disabled_reason)
        additional_directories = container.lossyArray(of: String.self, forKey: .additional_directories)?.elements
        slash_commands = container.lossyArray(of: String.self, forKey: .slash_commands)?.elements
        claude_code_version = container.lenient(String.self, forKey: .claude_code_version)
    }
    enum CodingKeys: String, CodingKey {
        case session_id, model, permissionMode, fast_mode_state, fast_mode_disabled_reason, additional_directories,
             slash_commands, claude_code_version
    }
}

private struct WireCommandsChanged: Decodable {
    let commands: JSONValue?
    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self).lenient(JSONValue.self, forKey: .commands)
        commands = value?.arrayValue == nil ? nil : value
    }
    enum CodingKeys: String, CodingKey { case commands }
}

private struct WireStatus: Decodable {
    let permissionMode: String?
    init(from decoder: Decoder) throws {
        permissionMode = try decoder.container(keyedBy: CodingKeys.self).lenient(String.self, forKey: .permissionMode)
    }
    enum CodingKeys: String, CodingKey { case permissionMode }
}

private struct WirePermissionDenied: Decodable {
    let tool_name: String
    let tool_use_id: String?
    let message: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tool_name = try container.decode(String.self, forKey: .tool_name)
        tool_use_id = container.lenient(String.self, forKey: .tool_use_id)
        message = container.lenient(String.self, forKey: .message)
    }
    enum CodingKeys: String, CodingKey { case tool_name, tool_use_id, message }
}

private struct WireControlRequestHead: Decodable {
    struct Body: Decodable { let subtype: String }
    let request: Body
}

private struct WireCancelRequest: Decodable { let request_id: String }

private struct WireCommandLifecycle: Decodable { let command_uuid: String; let state: String }

/// Only `task_id` is required: dropping a task from the list would end its row.
struct WireTask: Decodable {
    let task_id: String
    let task_type: String?
    let description: String?
    let start_time: Double?
    /// Set when a subagent started the task.
    let parent_task_id: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        task_type = container.lenient(String.self, forKey: .task_type)
        description = container.lenient(String.self, forKey: .description)
        start_time = container.lenient(Double.self, forKey: .start_time)
        parent_task_id = container.lenient(String.self, forKey: .parent_task_id)
    }
    enum CodingKeys: String, CodingKey { case task_id, task_type, description, start_time, parent_task_id }
}

struct WireTaskStarted: Decodable {
    let task_id: String
    let task_type: String?
    let description: String?
    let tool_use_id: String?
    let start_time: Double?
    /// nil when missing or unreadable. See docs/notes/implementation-notes.md#foreground-agent-start-time
    let written_at: Date?
    let is_backgrounded: Bool?
    let owned_by_subagent: Bool?
    let parent_task_id: String?
    let session_id: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        task_type = container.lenient(String.self, forKey: .task_type)
        description = container.lenient(String.self, forKey: .description)
        tool_use_id = container.lenient(String.self, forKey: .tool_use_id)
        start_time = container.lenient(Double.self, forKey: .start_time)
        written_at = container.lenient(String.self, forKey: .written_at).flatMap(WireTimestamp.parse)
        is_backgrounded = container.lenient(Bool.self, forKey: .is_backgrounded)
        owned_by_subagent = container.lenient(Bool.self, forKey: .owned_by_subagent)
        parent_task_id = container.lenient(String.self, forKey: .parent_task_id)
        session_id = container.lenient(String.self, forKey: .session_id)
    }
    enum CodingKeys: String, CodingKey {
        case task_id, task_type, description, tool_use_id, start_time, written_at, is_backgrounded, owned_by_subagent,
             parent_task_id, session_id
    }
}

/// ISO-8601 ("2026-12-19T13:06:19.938Z"), with or without fractional seconds.
enum WireTimestamp {
    static func parse(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

struct WireTaskUpdated: Decodable {
    struct Patch: Decodable {
        let status: String?
        let end_time: Double?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = container.lenient(String.self, forKey: .status)
            end_time = container.lenient(Double.self, forKey: .end_time)
        }
        enum CodingKeys: String, CodingKey { case status, end_time }
    }
    let task_id: String
    let patch: Patch?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        patch = container.lenient(Patch.self, forKey: .patch)
    }
    enum CodingKeys: String, CodingKey { case task_id, patch }
}

struct WireTaskNotification: Decodable {
    let task_id: String
    let status: String?
    let output_file: String?
    let summary: String?
    let owned_by_subagent: Bool?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        status = container.lenient(String.self, forKey: .status)
        output_file = container.lenient(String.self, forKey: .output_file)
        summary = container.lenient(String.self, forKey: .summary)
        owned_by_subagent = container.lenient(Bool.self, forKey: .owned_by_subagent)
    }
    enum CodingKeys: String, CodingKey { case task_id, status, output_file, summary, owned_by_subagent }
}

struct WireTaskProgress: Decodable {
    let task_id: String
    let description: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        description = container.lenient(String.self, forKey: .description)
    }
    enum CodingKeys: String, CodingKey { case task_id, description }
}

private struct WireBackgroundTasks: Decodable {
    /// nil when `tasks` is not an array or none of its elements decode; a real empty array stays empty.
    let tasks: [WireTask]?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let list = container.lossyArray(of: WireTask.self, forKey: .tasks),
              !(list.elements.isEmpty && list.count > 0) else {
            tasks = nil
            return
        }
        tasks = list.elements
    }
    enum CodingKeys: String, CodingKey { case tasks }
}

struct WireContentBlock: Decodable {
    let type: String
    let text: String?
    let thinking: String?
    let id: String?
    let name: String?
    let input: JSONValue?
}

struct WireAssistantMessage: Decodable {
    /// nil when missing or not a string.
    let id: String?
    let model: String?
    /// A `content` that is not an array fails the message, so it neither opens a turn nor shows anything.
    let content: [WireContentBlock]
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.lenient(String.self, forKey: .id)
        model = container.lenient(String.self, forKey: .model)
        guard let blocks = container.lossyArray(of: WireContentBlock.self, forKey: .content) else {
            throw DecodingError.dataCorruptedError(forKey: .content, in: container,
                                                   debugDescription: "assistant content is not an array")
        }
        content = blocks.elements
    }
    enum CodingKeys: String, CodingKey { case id, model, content }
}

private struct WireAssistantLine: Decodable {
    let message: WireAssistantMessage
    let thinking_duration_ms: Int?
    let commandOutput: (id: String, text: String)?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(WireAssistantMessage.self, forKey: .message)
        thinking_duration_ms = (container.lenient(Double.self, forKey: .thinking_duration_ms)
            ?? container.lenient(Double.self, forKey: .thinkingDurationMs))
            .flatMap { Int(exactly: $0.rounded()) }
        // See docs/notes/implementation-notes.md#local-command-output
        if message.model == "<synthetic>", container.contains(.local_command_source),
           !((try? container.decodeNil(forKey: .local_command_source)) ?? true) {
            let text = message.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
            commandOutput = (message.id ?? UUID().uuidString.lowercased(), LocalCommandText.stripped(text))
        } else {
            commandOutput = nil
        }
    }
    /// `thinkingDurationMs` is the history file's name for the field.
    enum CodingKeys: String, CodingKey { case message, thinking_duration_ms, thinkingDurationMs, local_command_source }
}

enum LocalCommandText {
    static func stripped(_ text: String) -> String {
        text.replacingOccurrences(of: "<local-command-stdout>", with: "")
            .replacingOccurrences(of: "</local-command-stdout>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct WireToolResult {
    let toolUseID: String
    let isError: Bool
    let content: JSONValue?
}

/// `toolUseResult`, `meta` and `permissionDecision` are the line's own fields, kept as raw JSON.
struct WireToolResults {
    let results: [WireToolResult]
    let toolUseResult: JSONValue?
    let meta: JSONValue?
    let permissionDecision: JSONValue?
}

private struct WireUserBlock: Decodable {
    let type: String
    let tool_use_id: String?
    let is_error: Bool?
    let content: JSONValue?
    var toolResult: WireToolResult? {
        tool_use_id.map { WireToolResult(toolUseID: $0, isError: is_error ?? false, content: content) }
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        tool_use_id = container.lenient(String.self, forKey: .tool_use_id)
        is_error = container.lenient(Bool.self, forKey: .is_error)
        content = container.lenient(JSONValue.self, forKey: .content)
    }
    enum CodingKeys: String, CodingKey { case type, tool_use_id, is_error, content }
}

private struct WireUserLine: Decodable {
    struct Message: Decodable {
        let content: [WireUserBlock]
        init(from decoder: Decoder) throws {
            // `content` is a plain string for some user lines; only block arrays carry tool results.
            let container = try decoder.container(keyedBy: CodingKeys.self)
            content = container.lossyArray(of: WireUserBlock.self, forKey: .content)?.elements ?? []
        }
        enum CodingKeys: String, CodingKey { case content }
    }
    let message: Message
    let tool_use_result: JSONValue?
    let tool_result_meta: JSONValue?
    let permissionDecision: JSONValue?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(Message.self, forKey: .message)
        tool_use_result = container.lenient(JSONValue.self, forKey: .tool_use_result)
            ?? container.lenient(JSONValue.self, forKey: .toolUseResult)
        tool_result_meta = container.lenient(JSONValue.self, forKey: .tool_result_meta)
        permissionDecision = container.lenient(JSONValue.self, forKey: .permissionDecision)
    }
    /// `toolUseResult` is the history file's name for the field.
    enum CodingKeys: String, CodingKey {
        case message, tool_use_result, tool_result_meta, toolUseResult, permissionDecision
    }
}

/// Each field decodes on its own; one that cannot be read is nil.
struct WireUsage: Decodable {
    var input_tokens: Int?
    var output_tokens: Int?
    var cache_creation_input_tokens: Int?
    var cache_read_input_tokens: Int?
    init() {}
    init(from decoder: Decoder) {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        input_tokens = container.lenient(Int.self, forKey: .input_tokens)
        output_tokens = container.lenient(Int.self, forKey: .output_tokens)
        cache_creation_input_tokens = container.lenient(Int.self, forKey: .cache_creation_input_tokens)
        cache_read_input_tokens = container.lenient(Int.self, forKey: .cache_read_input_tokens)
    }
    enum CodingKeys: String, CodingKey {
        case input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens
    }
}

/// Never fails to decode; `is_error` is true only when it reads as `true`.
struct WireResult: Decodable {
    var usage = WireUsage()
    var duration_ms: Double?
    var is_error = false
    /// For example `success`, `error_during_execution` or `error_max_turns`.
    var subtype: String?
    /// The final text, or the error text for a failed turn.
    var result: String?
    var errors: [String]?
    /// For example `completed`, `aborted_tools` or `max_turns`.
    var terminal_reason: String?
    var fast_mode_state: String?
    var fast_mode_disabled_reason: String?
    init() {}
    init(from decoder: Decoder) {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        usage = container.lenient(WireUsage.self, forKey: .usage) ?? WireUsage()
        duration_ms = container.lenient(Double.self, forKey: .duration_ms)
        is_error = container.lenient(Bool.self, forKey: .is_error) ?? false
        subtype = container.lenient(String.self, forKey: .subtype)
        result = container.lenient(String.self, forKey: .result)
        errors = container.lossyArray(of: String.self, forKey: .errors)?.elements
        terminal_reason = container.lenient(String.self, forKey: .terminal_reason)
        fast_mode_state = container.lenient(String.self, forKey: .fast_mode_state)
        fast_mode_disabled_reason = container.lenient(String.self, forKey: .fast_mode_disabled_reason)
    }
    enum CodingKeys: String, CodingKey {
        case usage, duration_ms, is_error, subtype, result, errors, terminal_reason, fast_mode_state,
             fast_mode_disabled_reason
    }
}

struct WireRateLimitWindow {
    let name: String
    let utilization: Double
    let resetsAt: Double?
    let status: String?
}

private struct WireRateLimitLine: Decodable {
    struct Info: Decodable {
        /// Fields decode on their own; a window without a utilization is skipped by the caller.
        struct Window: Decodable {
            let utilization: Double?
            let resetsAt: Double?
            let status: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                utilization = container.lenient(Double.self, forKey: .utilization)
                resetsAt = container.lenient(Double.self, forKey: .resetsAt)
                status = container.lenient(String.self, forKey: .status)
            }
            enum CodingKeys: String, CodingKey { case utilization, resetsAt, status }
        }
        let unifiedWindows: [String: Lenient<Window>]
    }
    let rate_limit_info: Info
    let written_at: Date?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rate_limit_info = try container.decode(Info.self, forKey: .rate_limit_info)
        written_at = container.lenient(String.self, forKey: .written_at).flatMap(WireTimestamp.parse)
    }
    enum CodingKeys: String, CodingKey { case rate_limit_info, written_at }
}
