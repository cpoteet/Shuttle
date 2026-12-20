import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#control-requests
enum ClaudeControl {
    static func requestLine(id: String, _ control: SessionControl) throws -> Data {
        let request: JSONValue = switch control {
        case .interrupt: ["subtype": "interrupt"]
        case .setModel(let model): ["subtype": "set_model", "model": .string(model)]
        case .setEffort(let effort): ["subtype": "apply_flag_settings", "settings": ["effortLevel": .string(effort)]]
        case .setPermissionMode(let mode): ["subtype": "set_permission_mode", "mode": .string(mode)]
        case .stopTask(let id): ["subtype": "stop_task", "task_id": .string(id)]
        case .setFastMode(let isOn): ["subtype": "apply_flag_settings", "settings": ["fastMode": .bool(isOn)]]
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

    /// Always a single line, ending in a newline.
    static func requestLine(id: String, request: JSONValue) throws -> Data {
        let envelope: JSONValue = ["type": "control_request", "request_id": .string(id), "request": request]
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
                            error: payload?["error"]?.stringValue ?? "Claude can't undo these changes.")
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
        case .interrupt, .stopTask, .setFastMode: []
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
            reply = .success(body.lenient(JSONValue.self, forKey: .response))
        case "error":
            let text = body.lenient(String.self, forKey: .error)?.trimmingCharacters(in: .whitespacesAndNewlines)
            reply = .error(text.flatMap { $0.isEmpty ? nil : $0 } ?? "No reason was given.")
        default:
            throw DecodingError.dataCorruptedError(forKey: .subtype, in: body,
                                                   debugDescription: "unknown control_response subtype")
        }
    }

    private enum OuterKeys: String, CodingKey { case response }
    private enum BodyKeys: String, CodingKey { case subtype, request_id, response, error }
}
