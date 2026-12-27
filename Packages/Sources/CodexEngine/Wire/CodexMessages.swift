import Foundation
import ShuttleCore

enum CodexError: Error, Equatable, LocalizedError {
    case cliMissing
    case rejected(code: Int, message: String)
    case closed
    case timedOut
    /// The server ended while a session was opening; `message` is what it printed.
    case exited(message: String)
    case catalogUnavailable
    case noTranscript
    case messageNotFound
    // See docs/notes/implementation-notes.md#codex-resume-mode
    case looserSandbox
    case notReadOnly
    case lastModeUnread(reason: String)

    var isRejection: Bool { if case .rejected = self { true } else { false } }

    private static let pickAMode = "Choose a permission mode other than Plan, and the session opens in it."

    var errorDescription: String? {
        switch self {
        case .cliMissing: "Codex was not found in Homebrew. Run “brew install --cask codex”, then try again."
        case .rejected(_, let message): "Codex did not accept the request: \(message)"
        case .closed: "Codex is no longer running in this session."
        case .timedOut: "Codex did not answer the request in time."
        case .exited(let message): "Codex stopped: \(message)"
        case .catalogUnavailable: "Codex did not list its models and commands."
        case .noTranscript: "This task's output is a log, not a transcript."
        case .messageNotFound: "Codex has no turn that begins with this message."
        case .looserSandbox:
            "Codex would have opened this session with more access than Shuttle showed. " + Self.pickAMode
        case .notReadOnly: "Codex would not open this session read-only, so Shuttle closed it."
        case .lastModeUnread(let reason):
            "Shuttle could not read which permission mode this session last used: "
                + (reason.hasSuffix(".") ? reason : reason + ".") + " " + Self.pickAMode
        }
    }
}

enum CodexIncoming: Sendable, Equatable {
    case notification(method: String, params: JSONValue)
    case serverRequest(id: JSONValue, method: String, params: JSONValue)
    case ended(exitCode: Int32, stderrTail: String)
}

enum CodexMessage: Equatable {
    case response(id: Int, result: Result<JSONValue, CodexError>)
    case notification(method: String, params: JSONValue)
    case serverRequest(id: JSONValue, method: String, params: JSONValue)

    /// Never shown and never acted on; see docs/notes/implementation-notes.md#codex-connection
    static let droppedNotifications: Set<String> = [
        "turn/moderationMetadata",
        "remoteControl/status/changed",
    ]

    /// nil for a line that is not a JSON-RPC message object.
    static func decode(_ line: Data) -> CodexMessage? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: line), value.objectValue != nil else {
            return nil
        }
        let params = value["params"] ?? .null
        if let method = value["method"]?.stringValue {
            if let id = value["id"], !id.isNull { return .serverRequest(id: id, method: method, params: params) }
            return .notification(method: method, params: params)
        }
        guard let number = value["id"]?.numberValue, let id = Int(exactly: number) else { return nil }
        if let error = value["error"], !error.isNull {
            let code = error["code"]?.numberValue.flatMap { Int(exactly: $0) } ?? 0
            return .response(id: id, result: .failure(.rejected(code: code, message: error["message"]?.stringValue ?? "")))
        }
        return .response(id: id, result: .success(value["result"] ?? .null))
    }

    static func line(_ message: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(message)
    }

    static func request(id: Int, method: String, params: JSONValue) -> JSONValue {
        ["id": .number(Double(id)), "method": .string(method), "params": params]
    }

    /// `params` is left out when null, as `initialized` is sent.
    static func notification(method: String, params: JSONValue) -> JSONValue {
        params.isNull ? ["method": .string(method)] : ["method": .string(method), "params": params]
    }

    static func response(id: JSONValue, result: JSONValue) -> JSONValue {
        ["id": id, "result": result]
    }

    static func errorResponse(id: JSONValue, code: Int, message: String) -> JSONValue {
        ["id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
}
