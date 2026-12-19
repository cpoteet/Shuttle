import Foundation

/// The subset of the CLI's stream-json lines Shuttle reads. Unknown types and subtypes decode
/// to `nil` and are ignored; unknown fields are ignored by `Decodable`. Fields and list elements
/// that Shuttle can do without decode leniently, so one odd value does not drop a whole line.
enum ClaudeWireEvent {
    case systemInit(sessionID: String?, model: String?)
    case taskStarted(WireTaskStarted)
    case taskUpdated(WireTaskUpdated)
    case taskNotification(WireTaskNotification)
    case backgroundTasksChanged([WireTask])
    case assistant(WireAssistantMessage)
    case user([WireToolResult])
    case result(WireResult)
    case rateLimit([WireRateLimitWindow])

    /// Returns nil for lines that are not JSON, not an object, or not a type Shuttle uses.
    static func decode(_ line: Data) -> ClaudeWireEvent? {
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(Head.self, from: line) else { return nil }
        switch head.type {
        case "system":
            switch head.subtype {
            case "init":
                let init_ = try? decoder.decode(WireInit.self, from: line)
                return .systemInit(sessionID: init_?.session_id, model: init_?.model)
            case "task_started": return (try? decoder.decode(WireTaskStarted.self, from: line)).map { .taskStarted($0) }
            case "task_updated": return (try? decoder.decode(WireTaskUpdated.self, from: line)).map { .taskUpdated($0) }
            case "task_notification":
                return (try? decoder.decode(WireTaskNotification.self, from: line)).map { .taskNotification($0) }
            case "background_tasks_changed":
                // A list that cannot be read emits nothing: an empty list would end every running task.
                guard let tasks = (try? decoder.decode(WireBackgroundTasks.self, from: line))?.tasks else { return nil }
                return .backgroundTasksChanged(tasks)
            default: return nil
            }
        case "assistant":
            guard !SubagentMarker.marks(line, decoder) else { return nil }
            return (try? decoder.decode(WireAssistantLine.self, from: line)).map { .assistant($0.message) }
        case "user":
            guard !SubagentMarker.marks(line, decoder) else { return nil }
            guard let wire = try? decoder.decode(WireUserLine.self, from: line) else { return nil }
            return .user(wire.message.content.compactMap { $0.type == "tool_result" ? $0.toolResult : nil })
        case "result":
            // Every result closes the turn, whatever its fields hold.
            return .result((try? decoder.decode(WireResult.self, from: line)) ?? WireResult())
        case "rate_limit_event":
            guard let wire = try? decoder.decode(WireRateLimitLine.self, from: line) else { return nil }
            return .rateLimit(wire.rate_limit_info.unifiedWindows
                .compactMap { name, window in
                    // A window without a readable utilization is skipped; the others still show.
                    window.value?.utilization.map {
                        WireRateLimitWindow(name: name, utilization: $0, resetsAt: window.value?.resetsAt)
                    }
                }
                .sorted { $0.name < $1.name })
        default:
            return nil
        }
    }
}

// MARK: - Lenient decoding

/// Holds `Value` when it decodes, nil otherwise, so one bad element of an array or dictionary
/// does not fail the whole collection.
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

    /// The decodable elements of the array at `key` (bad elements skipped) and the array's full
    /// length, or nil when there is no array at `key`.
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

/// A non-null `parent_tool_use_id` marks a subagent's own `assistant`/`user` line, sent in the
/// main stream. Shuttle skips those lines: they are not Claude's reply, and one arriving after
/// `result` would open a turn the CLI never started. (A later plan may show them nested.)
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

private struct WireInit: Decodable { let session_id: String?; let model: String? }

/// An element of `background_tasks_changed`. Only `task_id` is required: dropping a task from
/// the list would end its row, so the other fields fall back to nil.
struct WireTask: Decodable {
    let task_id: String
    let task_type: String?
    let description: String?
    let start_time: Double?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        task_type = container.lenient(String.self, forKey: .task_type)
        description = container.lenient(String.self, forKey: .description)
        start_time = container.lenient(Double.self, forKey: .start_time)
    }
    enum CodingKeys: String, CodingKey { case task_id, task_type, description, start_time }
}

/// `task_started`, `task_updated` and `task_notification` require only `task_id`, like
/// `WireTask`: a field that cannot be read is nil, so one odd value never drops the event.
struct WireTaskStarted: Decodable {
    let task_id: String
    let task_type: String?
    let description: String?
    let tool_use_id: String?
    let start_time: Double?
    /// When the CLI wrote the line (ISO-8601). A foreground agent's `task_started` has no
    /// `start_time` and the agent never appears in `background_tasks_changed`, so this is
    /// its only start. nil when missing or unreadable.
    let written_at: Date?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        task_type = container.lenient(String.self, forKey: .task_type)
        description = container.lenient(String.self, forKey: .description)
        tool_use_id = container.lenient(String.self, forKey: .tool_use_id)
        start_time = container.lenient(Double.self, forKey: .start_time)
        written_at = container.lenient(String.self, forKey: .written_at).flatMap(WireTimestamp.parse)
    }
    enum CodingKeys: String, CodingKey { case task_id, task_type, description, tool_use_id, start_time, written_at }
}

/// Reads the CLI's ISO-8601 timestamps ("2026-12-19T13:06:19.938Z"), with or without
/// fractional seconds.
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
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        task_id = try container.decode(String.self, forKey: .task_id)
        status = container.lenient(String.self, forKey: .status)
        output_file = container.lenient(String.self, forKey: .output_file)
        summary = container.lenient(String.self, forKey: .summary)
    }
    enum CodingKeys: String, CodingKey { case task_id, status, output_file, summary }
}

private struct WireBackgroundTasks: Decodable {
    /// nil when the list cannot be read: `tasks` is not an array, or none of its elements decode.
    /// A real empty array stays empty.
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
    let id: String?
    let name: String?
    let input: JSONValue?
}

struct WireAssistantMessage: Decodable {
    /// nil when missing or not a string.
    let id: String?
    /// Blocks that do not decode are skipped. A message whose `content` is not an array
    /// fails to decode, so it neither opens a turn nor shows anything.
    let content: [WireContentBlock]
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.lenient(String.self, forKey: .id)
        guard let blocks = container.lossyArray(of: WireContentBlock.self, forKey: .content) else {
            throw DecodingError.dataCorruptedError(forKey: .content, in: container,
                                                   debugDescription: "assistant content is not an array")
        }
        content = blocks.elements
    }
    enum CodingKeys: String, CodingKey { case id, content }
}

private struct WireAssistantLine: Decodable { let message: WireAssistantMessage }

struct WireToolResult {
    let toolUseID: String
    let isError: Bool
}

private struct WireUserBlock: Decodable {
    let type: String
    let tool_use_id: String?
    let is_error: Bool?
    var toolResult: WireToolResult? { tool_use_id.map { WireToolResult(toolUseID: $0, isError: is_error ?? false) } }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        tool_use_id = container.lenient(String.self, forKey: .tool_use_id)
        is_error = container.lenient(Bool.self, forKey: .is_error)
    }
    enum CodingKeys: String, CodingKey { case type, tool_use_id, is_error }
}

private struct WireUserLine: Decodable {
    struct Message: Decodable {
        let content: [WireUserBlock]
        init(from decoder: Decoder) throws {
            // `content` is a plain string for some user lines; only block arrays carry tool results.
            // Blocks that do not decode are skipped.
            let container = try decoder.container(keyedBy: CodingKeys.self)
            content = container.lossyArray(of: WireUserBlock.self, forKey: .content)?.elements ?? []
        }
        enum CodingKeys: String, CodingKey { case content }
    }
    let message: Message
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

/// A `result` line. Decoding never fails: a field that cannot be read is nil (or zero usage),
/// and `is_error` is true only when it reads as `true`.
struct WireResult: Decodable {
    var usage = WireUsage()
    var duration_ms: Double?
    var is_error = false
    /// For example `success`, `error_during_execution` or `error_max_turns`.
    var subtype: String?
    /// The final text, or the error text for a failed turn.
    var result: String?
    init() {}
    init(from decoder: Decoder) {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        usage = container.lenient(WireUsage.self, forKey: .usage) ?? WireUsage()
        duration_ms = container.lenient(Double.self, forKey: .duration_ms)
        is_error = container.lenient(Bool.self, forKey: .is_error) ?? false
        subtype = container.lenient(String.self, forKey: .subtype)
        result = container.lenient(String.self, forKey: .result)
    }
    enum CodingKeys: String, CodingKey { case usage, duration_ms, is_error, subtype, result }
}

struct WireRateLimitWindow {
    let name: String
    let utilization: Double
    let resetsAt: Double?
}

private struct WireRateLimitLine: Decodable {
    struct Info: Decodable {
        /// Fields decode on their own; a window without a utilization is skipped by the caller.
        struct Window: Decodable {
            let utilization: Double?
            let resetsAt: Double?
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                utilization = container.lenient(Double.self, forKey: .utilization)
                resetsAt = container.lenient(Double.self, forKey: .resetsAt)
            }
            enum CodingKeys: String, CodingKey { case utilization, resetsAt }
        }
        let unifiedWindows: [String: Lenient<Window>]
    }
    let rate_limit_info: Info
}
