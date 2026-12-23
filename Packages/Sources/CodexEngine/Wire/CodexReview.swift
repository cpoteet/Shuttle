import Foundation
import ShuttleCore

/// An Auto-review that kept an action from running. See docs/notes/implementation-notes.md#codex-auto-review
struct CodexReview: Equatable, Sendable {
    let id: String
    let isDenied: Bool
    /// False for an action the notice can't name exactly, or whose record Codex wouldn't take back.
    let canBeAllowed: Bool
    /// What it kept from running, for the user.
    let action: String
    let rationale: String?
    /// Codex's own record of the denial, which it takes back to allow the action once.
    let event: JSONValue

    /// nil for a review that approved, or that ended with its turn. `cwd`: the session's, which goes without saying.
    init?(_ params: JSONValue, cwd: String? = nil) {
        guard let id = params["reviewId"]?.stringValue, let review = params["review"], let action = params["action"],
              let status = review["status"]?.stringValue, status == "denied" || status == "timedOut" else { return nil }
        self.id = id
        isDenied = status == "denied"
        let place = action["cwd"]?.stringValue.flatMap { $0 == cwd ? nil : " in \($0)" } ?? ""
        let description = Self.description(of: action).map { $0 + place }
        self.action = description ?? "an action Shuttle doesn’t know"
        canBeAllowed = isDenied && description != nil && action["type"] != "writeStdin"
        rationale = review["rationale"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        event = [
            "id": .string(id), "target_item_id": params["targetItemId"] ?? .null, "turn_id": params["turnId"] ?? "",
            "started_at_ms": params["startedAtMs"] ?? .null, "completed_at_ms": params["completedAtMs"] ?? .null,
            "status": .string(isDenied ? "denied" : "timed_out"), "risk_level": review["riskLevel"] ?? .null,
            "user_authorization": review["userAuthorization"] ?? .null, "rationale": review["rationale"] ?? .null,
            "decision_source": params["decisionSource"] ?? .null, "action": Self.recorded(action),
        ]
    }

    func text(requester: String?) -> String {
        let whose = requester.map { " by \($0)" } ?? ""
        let reason = rationale.map { ": \($0)" } ?? "."
        return isDenied ? "Codex’s Auto-review blocked “\(action)”\(whose)\(reason)"
            : "Codex’s Auto-review ran out of time, so “\(action)”\(whose) did not run."
    }

    /// nil unless it says exactly what would be allowed.
    private static func description(of action: JSONValue) -> String? {
        func list(_ key: String, separator: String) -> String? {
            let parts = (action[key]?.arrayValue ?? []).compactMap(\.stringValue)
            return parts.isEmpty ? nil : parts.joined(separator: separator)
        }
        return switch action["type"]?.stringValue {
        case "command": action["command"]?.stringValue.map(CodexItems.displayCommand)
        case "execve":
            both(action["program"]?.stringValue, action["argv"]?.arrayValue).map { program, arguments in
                ([program] + arguments.dropFirst().compactMap(\.stringValue)).joined(separator: " ")
            }
        case "writeStdin": action["stdin"]?.stringValue.map { "typing \($0) into a running command" }
        case "applyPatch": list("files", separator: ", ").map { "editing \($0)" }
        case "networkAccess":
            both(action["host"]?.stringValue, action["port"]?.numberValue.flatMap { Int(exactly: $0) }).map {
                "connecting to \($0):\($1) (\(action["protocol"]?.stringValue ?? "unknown protocol"))"
            }
        case "mcpToolCall":
            both(action["server"]?.stringValue, action["toolName"]?.stringValue).map { "\($0).\($1)" }
        case "requestPermissions": action["permissions"].flatMap(CodexPermissions.summary)
        default: nil
        }
    }

    /// The record's spelling: snake case for the keys, the type, the source and the protocol.
    private static func recorded(_ action: JSONValue) -> JSONValue {
        guard var fields = snakeKeys(action).objectValue else { return action }
        if case .object(var permissions)? = fields["permissions"] {
            permissions["file_system"] = permissions["file_system"].map(recordedFileSystem)
            fields["permissions"] = .object(permissions)
        }
        for key in ["type", "source", "protocol"] {
            if let value = fields[key]?.stringValue { fields[key] = .string(snake(value)) }
        }
        return .object(fields)
    }

    /// The record takes either the entries or the older path lists, and nothing of the other, not even a null.
    private static func recordedFileSystem(_ fileSystem: JSONValue) -> JSONValue {
        guard let fields = fileSystem.objectValue else { return fileSystem }
        let hasEntries = fields["entries"]?.arrayValue != nil
        let kept: Set = hasEntries ? ["entries", "glob_scan_max_depth"] : ["read", "write"]
        return .object(fields.filter { kept.contains($0.key) })
    }

    private static func snakeKeys(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(let fields): .object(Dictionary(fields.map { (snake($0.key), snakeKeys($0.value)) }) { $1 })
        case .array(let items): .array(items.map(snakeKeys))
        default: value
        }
    }

    private static func snake(_ text: String) -> String {
        text.reduce(into: "") { $0 += $1.isUppercase ? "_" + $1.lowercased() : String($1) }
    }
}
