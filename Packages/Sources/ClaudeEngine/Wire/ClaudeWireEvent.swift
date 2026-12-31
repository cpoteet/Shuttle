import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#lenient-decoding
enum ClaudeWireEvent {
    case systemInit(WireInit)
    /// The session's full command list, sent when the CLI's commands or skills change.
    case commandsChanged(JSONValue)
    case status(permissionMode: String)
    case permissionDenied(toolUseID: String?, toolName: String, message: String, agentID: String?)
    /// `reason` is the line's subtype.
    case modelSwitched(reason: String, from: String?, to: String?)
    case taskStarted(WireTaskStarted)
    case taskUpdated(WireTaskUpdated)
    case taskNotification(WireTaskNotification)
    case taskProgress(WireTaskProgress)
    case backgroundTasksChanged([WireTask])
    /// `updates`: the thinking blocks that are notes to the user, by their place in the line's content.
    case assistant(WireAssistantMessage, thinkingDurationMs: Int?, updates: Set<Int>)
    /// A local command's output, which the CLI sends as an assistant line of its own.
    case commandOutput(id: String, text: String)
    case streamEvent(WireStreamEvent)
    case user(WireToolResults)
    /// A message another session or a subagent sent, which the CLI repeats as it hands it to the model.
    case peerMessage(WirePeerMessage)
    case peerMessageHeld(WirePeerHold)
    /// A subagent's own tool calls, and the model that wrote the line; nothing else of its replies is kept.
    case subagentReply(parent: String?, model: String?, calls: [WireContentBlock])
    case subagentResults(parent: String?, WireToolResults)
    case result(WireResult)
    case rateLimit([WireRateLimitWindow], writtenAt: Date?)
    case controlResponse(requestID: String, reply: ClaudeControlReply)
    case permissionPrompt(WirePermissionPrompt)
    case elicitation(requestID: String, JSONValue)
    /// JSON-RPC for a tool server that runs in Shuttle.
    case serverMessage(requestID: String, server: String, message: JSONValue)
    /// A turn ended; `crons` is what the session has scheduled.
    case hookCalled(requestID: String, crons: JSONValue?)
    /// Any other request, or one that can't be read; the CLI waits for an answer to it too.
    case unhandledRequest(requestID: String, subtype: String)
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
                    .permissionDenied(toolUseID: $0.tool_use_id, toolName: $0.tool_name, message: $0.message ?? "",
                                      agentID: $0.agent_id)
                }
            case "model_fallback", "model_refusal_fallback", "model_consent_fallback":
                let wire = try? decoder.decode(WireModelSwitch.self, from: line)
                return .modelSwitched(reason: head.subtype ?? "", from: wire?.original_model, to: wire?.fallback_model)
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
            case "peer_message_hold":
                guard let hold = try? decoder.decode(WirePeerHold.self, from: line),
                      hold.state == "held" else { return nil }
                return .peerMessageHeld(hold)
            default: return nil
            }
        case "assistant":
            if head.isSubagentLine { return subagentReply(line, of: head.parent, decoder) }
            guard let wire = try? decoder.decode(WireAssistantLine.self, from: line) else { return nil }
            if let output = wire.commandOutput { return .commandOutput(id: output.id, text: output.text) }
            return .assistant(wire.message, thinkingDurationMs: wire.thinking_duration_ms, updates: wire.updates)
        case "stream_event":
            guard !head.isSubagentLine else { return nil }
            return WireStreamEvent.decode(line, decoder).map { .streamEvent($0) }
        case "user":
            if head.isSubagentLine { return subagentResults(line, of: head.parent, decoder) }
            guard !head.isReplay else {
                return (try? decoder.decode(WirePeerMessage.self, from: line)).flatMap {
                    $0.origin.kind == "peer" ? .peerMessage($0) : nil
                }
            }
            return (try? decoder.decode(WireUserLine.self, from: line)).map { .user($0.toolResults) }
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
            guard let head = try? decoder.decode(WireControlRequestHead.self, from: line) else { return nil }
            let subtype = head.request["subtype"]?.stringValue ?? "unnamed"
            if subtype == "can_use_tool", let prompt = try? decoder.decode(WirePermissionPrompt.self, from: line) {
                return .permissionPrompt(prompt)
            }
            if subtype == "elicitation" { return .elicitation(requestID: head.request_id, head.request) }
            if subtype == "mcp_message", let server = head.request["server_name"]?.stringValue,
               let message = head.request["message"] {
                return .serverMessage(requestID: head.request_id, server: server, message: message)
            }
            if subtype == "hook_callback" {
                return .hookCalled(requestID: head.request_id, crons: head.request["input"]?["session_crons"])
            }
            return .unhandledRequest(requestID: head.request_id, subtype: subtype)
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

    private static func subagentReply(_ line: Data, of parent: String?, _ decoder: JSONDecoder) -> ClaudeWireEvent? {
        guard let wire = try? decoder.decode(WireAssistantLine.self, from: line) else { return nil }
        let calls = wire.message.content.filter { $0.type == "tool_use" }
        let model = wire.message.model.flatMap { $0.isEmpty || $0 == "<synthetic>" ? nil : $0 }
        return calls.isEmpty && model == nil ? nil : .subagentReply(parent: parent, model: model, calls: calls)
    }

    private static func subagentResults(_ line: Data, of parent: String?, _ decoder: JSONDecoder) -> ClaudeWireEvent? {
        guard let wire = try? decoder.decode(WireUserLine.self, from: line) else { return nil }
        let results = wire.toolResults
        return results.results.isEmpty ? nil : .subagentResults(parent: parent, results)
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
        // Most lines lack most keys, and building the error costs more than looking.
        guard contains(key) else { return nil }
        return try? decode(T.self, forKey: key)
    }

    /// The elements that decode and the array's full length; nil when there is no array at `key`.
    func lossyArray<T: Decodable>(of type: T.Type, forKey key: Key) -> (elements: [T], count: Int)? {
        guard let all = try? decode([Lenient<T>].self, forKey: key) else { return nil }
        return (all.compactMap(\.value), all.count)
    }
}

// MARK: - Wire payloads (field names follow the CLI's JSON)

/// All a line is routed by, read together: each decode scans the whole line.
private struct Head: Decodable {
    let type: String
    let subtype: String?
    // See docs/notes/implementation-notes.md#subagent-lines-are-skipped
    let isSubagentLine: Bool
    /// The call that started the subagent.
    let parent: String?
    /// The CLI's replay of a local command's output (`isReplay: true`) is not a user message.
    let isReplay: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        subtype = container.lenient(String.self, forKey: .subtype)
        isSubagentLine = container.contains(.parent_tool_use_id)
            && !((try? container.decodeNil(forKey: .parent_tool_use_id)) ?? true)
        parent = container.lenient(String.self, forKey: .parent_tool_use_id)
        isReplay = container.lenient(Bool.self, forKey: .isReplay) ?? false
    }
    enum CodingKeys: String, CodingKey { case type, subtype, parent_tool_use_id, isReplay }
}

struct WireServerState: Decodable {
    let name: String
    let status: String
}

/// Each field is nil when missing or unreadable.
struct WireInit: Decodable {
    var session_id: String?
    var cwd: String?
    var model: String?
    var permissionMode: String?
    var fast_mode_state: String?
    var fast_mode_disabled_reason: String?
    var additional_directories: [String]?
    var slash_commands: [String]?
    var claude_code_version: String?
    var mcp_servers: [WireServerState]?
    init() {}
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session_id = container.lenient(String.self, forKey: .session_id)
        cwd = container.lenient(String.self, forKey: .cwd)
        model = container.lenient(String.self, forKey: .model)
        permissionMode = container.lenient(String.self, forKey: .permissionMode)
        fast_mode_state = container.lenient(String.self, forKey: .fast_mode_state)
        fast_mode_disabled_reason = container.lenient(String.self, forKey: .fast_mode_disabled_reason)
        additional_directories = container.lossyArray(of: String.self, forKey: .additional_directories)?.elements
        slash_commands = container.lossyArray(of: String.self, forKey: .slash_commands)?.elements
        claude_code_version = container.lenient(String.self, forKey: .claude_code_version)
        mcp_servers = container.lossyArray(of: WireServerState.self, forKey: .mcp_servers)?.elements
    }
    enum CodingKeys: String, CodingKey {
        case session_id, cwd, model, permissionMode, fast_mode_state, fast_mode_disabled_reason, additional_directories,
             slash_commands, claude_code_version, mcp_servers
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
    let agent_id: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agent_id = container.lenient(String.self, forKey: .agent_id)
        tool_name = try container.decode(String.self, forKey: .tool_name)
        tool_use_id = container.lenient(String.self, forKey: .tool_use_id)
        message = container.lenient(String.self, forKey: .message)
    }
    enum CodingKeys: String, CodingKey { case tool_name, tool_use_id, message, agent_id }
}

private struct WireControlRequestHead: Decodable {
    let request_id: String
    let request: JSONValue
}

private struct WireModelSwitch: Decodable {
    let original_model: String?
    let fallback_model: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        original_model = container.lenient(String.self, forKey: .original_model)
        fallback_model = container.lenient(String.self, forKey: .fallback_model)
    }
    enum CodingKeys: String, CodingKey { case original_model, fallback_model }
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
    var is_backgrounded: Bool?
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
        let is_backgrounded: Bool?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = container.lenient(String.self, forKey: .status)
            end_time = container.lenient(Double.self, forKey: .end_time)
            is_backgrounded = container.lenient(Bool.self, forKey: .is_backgrounded)
        }
        enum CodingKeys: String, CodingKey { case status, end_time, is_backgrounded }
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
    let updates: Set<Int>
    let commandOutput: (id: String, text: String)?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(WireAssistantMessage.self, forKey: .message)
        thinking_duration_ms = (container.lenient(Double.self, forKey: .thinking_duration_ms)
            ?? container.lenient(Double.self, forKey: .thinkingDurationMs))
            .flatMap { Int(exactly: $0.rounded()) }
        // See docs/notes/implementation-notes.md#progress-updates
        let isSavedUpdate = container.lenient(Bool.self, forKey: .staysIfReplyIsCut) == true
            || container.lenient(String.self, forKey: .thinkingDisplay) == "updates"
        updates = isSavedUpdate ? Set(message.content.indices)
            : Set(container.lossyArray(of: Int.self, forKey: .narration_block_indexes)?.elements ?? [])
        // See docs/notes/implementation-notes.md#local-command-output
        if message.model == "<synthetic>", container.contains(.local_command_source),
           !((try? container.decodeNil(forKey: .local_command_source)) ?? true) {
            let text = message.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
            // The line's own id is the one that gets saved.
            let id = container.lenient(String.self, forKey: .uuid) ?? message.id ?? UUID().uuidString.lowercased()
            commandOutput = (id, LocalCommandText.stripped(text))
        } else {
            commandOutput = nil
        }
    }
    /// `thinkingDurationMs` is the history file's name for the field.
    enum CodingKeys: String, CodingKey {
        case message, uuid, thinking_duration_ms, thinkingDurationMs, local_command_source
        case narration_block_indexes, staysIfReplyIsCut, thinkingDisplay
    }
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
    let writtenAt: Date?
}

struct WirePeerMessage: Decodable {
    let origin: PeerOrigin
    let text: String
    let uuid: String?
    let timestamp: Date?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        origin = try container.decode(PeerOrigin.self, forKey: .origin)
        let content = container.lenient(JSONValue.self, forKey: .message)?["content"]
        text = ClaudeTools.resultText(content) ?? ""
        uuid = container.lenient(String.self, forKey: .uuid)
        timestamp = container.lenient(String.self, forKey: .timestamp).flatMap(WireTimestamp.parse)
    }
    enum CodingKeys: String, CodingKey { case origin, message, uuid, timestamp }
}

struct WirePeerHold: Decodable {
    let state: String?
    let hold_id: String?
    let message_uuid: String?
    let from: String?
    let from_name: String?
    let timestamp: Date?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = container.lenient(String.self, forKey: .state)
        hold_id = container.lenient(String.self, forKey: .hold_id)
        message_uuid = container.lenient(String.self, forKey: .message_uuid)
        from = container.lenient(String.self, forKey: .from)
        from_name = container.lenient(String.self, forKey: .from_name)
        timestamp = container.lenient(String.self, forKey: .timestamp).flatMap(WireTimestamp.parse)
    }
    enum CodingKeys: String, CodingKey { case state, hold_id, message_uuid, from, from_name, timestamp }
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
    var toolResults: WireToolResults {
        WireToolResults(results: message.content.compactMap { $0.type == "tool_result" ? $0.toolResult : nil },
                        toolUseResult: tool_use_result, meta: tool_result_meta,
                        permissionDecision: permissionDecision, writtenAt: timestamp)
    }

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
    let timestamp: Date?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(Message.self, forKey: .message)
        tool_use_result = container.lenient(JSONValue.self, forKey: .tool_use_result)
            ?? container.lenient(JSONValue.self, forKey: .toolUseResult)
        tool_result_meta = container.lenient(JSONValue.self, forKey: .tool_result_meta)
        permissionDecision = container.lenient(JSONValue.self, forKey: .permissionDecision)
        timestamp = container.lenient(String.self, forKey: .timestamp).flatMap(WireTimestamp.parse)
    }
    /// `toolUseResult` is the history file's name for the field.
    enum CodingKeys: String, CodingKey {
        case message, tool_use_result, tool_result_meta, toolUseResult, permissionDecision, timestamp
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
