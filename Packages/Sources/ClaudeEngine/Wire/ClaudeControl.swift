import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#control-requests
enum ClaudeControl {
    static func requestLine(id: String, _ control: SessionControl) throws -> Data {
        let request: JSONValue = switch control {
        case .interrupt: ["subtype": "interrupt"]
        // See docs/notes/implementation-notes.md#send-now
        case .sendNow: ["subtype": "background_tasks"]
        case .setModel(let model): ["subtype": "set_model", "model": .string(model)]
        case .setEffort(let effort): ["subtype": "apply_flag_settings", "settings": ["effortLevel": .string(effort)]]
        case .setPermissionMode(let mode): ["subtype": "set_permission_mode", "mode": .string(mode)]
        case .stopTask(let id): ["subtype": "stop_task", "task_id": .string(id)]
        case .setFastMode(let isOn): ["subtype": "apply_flag_settings", "settings": ["fastMode": .bool(isOn)]]
        case .setName(let name): ["subtype": "rename_session", "title": .string(name)]
        case .setExtraFolders(let folders):
            // See docs/notes/implementation-notes.md#extra-folders
            ["subtype": "apply_flag_settings", "settings": ["permissions": [
                "additionalDirectories": .array(folders.map { .string($0.standardizedFileURL.path) }),
            ]]]
        }
        return try requestLine(id: id, request: request)
    }

    static func rewindFilesLine(id: String, userMessageID: UUID, preview: Bool) throws -> Data {
        var request: [String: JSONValue] = ["subtype": "rewind_files",
                                            "user_message_id": .string(userMessageID.uuidString.lowercased())]
        if preview { request["dry_run"] = true }
        return try requestLine(id: id, request: .object(request))
    }

    static func rewindConversationLine(id: String, userMessageID: UUID) throws -> Data {
        try requestLine(id: id, request: ["subtype": "rewind_conversation",
                                          "target_message_uuid": .string(userMessageID.uuidString.lowercased())])
    }

    enum Rewind: Equatable {
        case done
        /// The reply before hasn't quite ended for the CLI.
        case busy
        /// A later message is still there.
        case stale
        case refused(String)
    }

    static func rewind(from payload: JSONValue?) -> Rewind {
        if payload?["rewound"]?.boolValue == true { return .done }
        switch payload?["reason"]?.stringValue {
        case "turn_running": return .busy
        case "stale_target": return .stale
        case "target_not_found":
            return .refused("Claude Code no longer has this message loaded, because the conversation was summarized "
                + "since. You can still fork from it.")
        default:
            return .refused("Claude Code could not go back to this message: "
                + "\(payload?["error"]?.stringValue ?? "no answer").")
        }
    }

    /// Always a single line, ending in a newline.
    static func requestLine(id: String, request: JSONValue) throws -> Data {
        try line(["type": "control_request", "request_id": .string(id), "request": request])
    }

    /// The answer to a request of the CLI's own.
    static func answerLine(to requestID: String, _ response: JSONValue) throws -> Data {
        try line(["type": "control_response",
                  "response": ["subtype": "success", "request_id": .string(requestID), "response": response]])
    }

    static func refusalLine(to requestID: String) throws -> Data {
        try line(["type": "control_response", "response": [
            "subtype": "error", "request_id": .string(requestID), "error": "Shuttle does not handle this request.",
        ]])
    }

    private static func line(_ envelope: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(envelope)
        line.append(0x0A)
        return line
    }

    // See docs/notes/implementation-notes.md#undo
    static func fileUndo(from payload: JSONValue?, preview: Bool) -> FileUndo {
        let canUndo = payload?["canRewind"]?.boolValue ?? (payload != nil && !preview)
        guard canUndo else {
            return FileUndo(canUndo: false, files: [],
                            error: payload?["error"]?.stringValue ?? "Claude Code can't undo these changes.")
        }
        let files = preview ? (payload?["filesChanged"]?.arrayValue ?? []).compactMap(\.stringValue) : []
        return FileUndo(canUndo: true, files: files, error: nil)
    }

    static func events(after control: SessionControl, payload: JSONValue?) -> [EngineEvent] {
        switch control {
        case .setModel(let model): [.modelChanged(payload?["model"]?.stringValue ?? model)]
        case .setEffort(let effort): [.effortChanged(effort)]
        case .setPermissionMode(let mode): [.permissionModeChanged(payload?["mode"]?.stringValue ?? mode)]
        case .setExtraFolders(let folders): [.extraFoldersChanged(folders)]
        case .interrupt, .sendNow, .stopTask, .setFastMode, .setName: []
        }
    }
}

enum ClaudeControlReply: Equatable, Sendable {
    /// nil when the reply has no `response` (the CLI sends none for `apply_flag_settings`).
    case success(JSONValue?)
    case error(String)
}

struct WireControlResponse: Decodable {
    let requestID: String
    let reply: ClaudeControlReply

    init(from decoder: Decoder) throws {
        let body = try decoder.container(keyedBy: OuterKeys.self).nestedContainer(keyedBy: BodyKeys.self,
                                                                                    forKey: .response)
        requestID = try body.decode(String.self, forKey: .request_id)
        switch body.lenient(String.self, forKey: .subtype) {
        case "success":
            reply = .success(Self.payload(of: body, requestID: requestID))
        case "error":
            let text = body.lenient(String.self, forKey: .error)?.trimmingCharacters(in: .whitespacesAndNewlines)
            reply = .error(text.flatMap { $0.isEmpty ? nil : $0 } ?? "No reason was given.")
        default:
            throw DecodingError.dataCorruptedError(forKey: .subtype, in: body,
                                                   debugDescription: "unknown control_response subtype")
        }
    }

    // See docs/notes/implementation-notes.md#plan-usage-from-the-cli
    private static func payload(of body: KeyedDecodingContainer<BodyKeys>, requestID: String) -> JSONValue? {
        if requestID == ClaudeInitialize.requestID {
            return body.lenient(NarrowInitializeReply.self, forKey: .response)?.value
        }
        if requestID.hasPrefix(ClaudeUsage.requestIDPrefix) {
            return body.lenient(NarrowUsageReply.self, forKey: .response)?.value
        }
        if requestID.hasPrefix(ClaudeSettings.requestIDPrefix) {
            return body.lenient(NarrowSettingsReply.self, forKey: .response)?.value
        }
        if requestID.hasPrefix(ClaudeServers.requestIDPrefix) {
            return body.lenient(NarrowServersReply.self, forKey: .response)?.value
        }
        if requestID.hasPrefix(ClaudeContext.requestIDPrefix) {
            return body.lenient(NarrowContextReply.self, forKey: .response)?.value
        }
        return body.lenient(JSONValue.self, forKey: .response)
    }

    private enum OuterKeys: String, CodingKey { case response }
    private enum BodyKeys: String, CodingKey { case subtype, request_id, response, error }
}

// MARK: - Replies decoded only in part

/// The `initialize` keys Shuttle reads; of `account`, only `subscriptionType`.
private struct NarrowInitializeReply: Decodable {
    let value: JSONValue

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var object: [String: JSONValue] = [:]
        for key in [CodingKeys.models, .commands, .fast_mode_state, .fast_mode_disabled_reason,
                    .current_permission_mode] {
            if let value = container.lenient(JSONValue.self, forKey: key) { object[key.rawValue] = value }
        }
        if let plan = (try? container.nestedContainer(keyedBy: AccountKeys.self, forKey: .account))?
            .lenient(String.self, forKey: .subscriptionType) {
            object["account"] = ["subscriptionType": .string(plan)]
        }
        value = .object(object)
    }

    enum CodingKeys: String, CodingKey {
        case models, commands, fast_mode_state, fast_mode_disabled_reason, current_permission_mode, account
    }
    enum AccountKeys: String, CodingKey { case subscriptionType }
}

/// The `get_usage` keys Shuttle reads: `subscription_type` and the fields of each `rate_limits.limits` entry it maps.
private struct NarrowUsageReply: Decodable {
    let value: JSONValue

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var object: [String: JSONValue] = [:]
        if let plan = container.lenient(String.self, forKey: .subscription_type) {
            object["subscription_type"] = .string(plan)
        }
        if let limits = (try? container.nestedContainer(keyedBy: RateLimitKeys.self, forKey: .rate_limits))?
            .lossyArray(of: Limit.self, forKey: .limits) {
            object["rate_limits"] = ["limits": .array(limits.elements.map(\.value))]
        }
        value = .object(object)
    }

    enum CodingKeys: String, CodingKey { case subscription_type, rate_limits }
    enum RateLimitKeys: String, CodingKey { case limits }

    struct Limit: Decodable {
        let value: JSONValue

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var object: [String: JSONValue] = [:]
            for key in [CodingKeys.kind, .severity, .resets_at, .scope_key] {
                if let text = container.lenient(String.self, forKey: key) { object[key.rawValue] = .string(text) }
            }
            for key in [CodingKeys.percent, .percent_precise] {
                if let number = container.lenient(Double.self, forKey: key) { object[key.rawValue] = .number(number) }
            }
            if let name = (try? container.nestedContainer(keyedBy: ScopeKeys.self, forKey: .scope))
                .flatMap({ try? $0.nestedContainer(keyedBy: ModelKeys.self, forKey: .model) })?
                .lenient(String.self, forKey: .display_name) {
                object["scope"] = ["model": ["display_name": .string(name)]]
            }
            value = .object(object)
        }

        enum CodingKeys: String, CodingKey {
            case kind, severity, resets_at, scope_key, percent, percent_precise, scope
        }
        enum ScopeKeys: String, CodingKey { case model }
        enum ModelKeys: String, CodingKey { case display_name }
    }
}
