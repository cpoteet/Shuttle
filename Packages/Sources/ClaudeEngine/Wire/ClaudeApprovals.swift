import Foundation
import ShuttleCore

/// A `can_use_tool` control request. Only `request_id` and `tool_name` are required.
struct WirePermissionPrompt: Decodable {
    let requestID: String
    let toolName: String
    let displayName: String?
    let input: JSONValue?
    let description: String?
    let suggestions: [JSONValue]
    let toolUseID: String?

    init(from decoder: Decoder) throws {
        let outer = try decoder.container(keyedBy: OuterKeys.self)
        requestID = try outer.decode(String.self, forKey: .request_id)
        let body = try outer.nestedContainer(keyedBy: BodyKeys.self, forKey: .request)
        toolName = try body.decode(String.self, forKey: .tool_name)
        displayName = body.lenient(String.self, forKey: .display_name)
        input = body.lenient(JSONValue.self, forKey: .input)
        description = body.lenient(String.self, forKey: .description)
        suggestions = body.lenient([JSONValue].self, forKey: .permission_suggestions) ?? []
        toolUseID = body.lenient(String.self, forKey: .tool_use_id)
    }

    private enum OuterKeys: String, CodingKey { case request_id, request }
    private enum BodyKeys: String, CodingKey {
        case tool_name, display_name, input, description, permission_suggestions, tool_use_id
    }
}

// See docs/notes/implementation-notes.md#approvals
enum ClaudeApprovals {
    struct Pending {
        let input: JSONValue
        let sessionRules: [JSONValue]
    }

    static let answerSeparator = ", "

    static func request(from prompt: WirePermissionPrompt,
                        summary: (String, JSONValue?) -> String) -> (ApprovalRequest, Pending) {
        let input = prompt.input ?? [:]
        let sessionRules = prompt.suggestions
            .filter { $0["type"]?.stringValue == "addRules" }
            .compactMap { suggestion -> JSONValue? in
                guard var fields = suggestion.objectValue else { return nil }
                fields["destination"] = "session"
                return .object(fields)
            }
        let kind: ApprovalRequest.Kind
        if prompt.toolName == "AskUserQuestion", let questions = questions(in: input) {
            kind = .questions(questions)
        } else if prompt.toolName == "ExitPlanMode", let plan = input["plan"]?.stringValue {
            kind = .plan(text: plan)
        } else {
            let name = prompt.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? prompt.toolName
            kind = .tool(name: name, summary: summary(prompt.toolName, input), detail: prompt.description,
                         canAllowForSession: !sessionRules.isEmpty)
        }
        let request = ApprovalRequest(id: prompt.requestID, toolCallID: prompt.toolUseID, kind: kind)
        return (request, Pending(input: input, sessionRules: sessionRules))
    }

    /// A `control_response` line, ending in a newline; nil only if it cannot be encoded.
    static func replyLine(requestID: String, pending: Pending, decision: ApprovalDecision) -> Data? {
        let response: JSONValue
        switch decision {
        case .allow:
            response = ["behavior": "allow", "updatedInput": pending.input]
        case .allowForSession:
            var fields: [String: JSONValue] = ["behavior": "allow", "updatedInput": pending.input]
            if !pending.sessionRules.isEmpty { fields["updatedPermissions"] = .array(pending.sessionRules) }
            response = .object(fields)
        case .deny(let message):
            response = ["behavior": "deny", "message": .string(message)]
        case .answer(let answers):
            var input = pending.input.objectValue ?? [:]
            input["answers"] = .object(answers.mapValues { .string($0.joined(separator: answerSeparator)) })
            response = ["behavior": "allow", "updatedInput": .object(input)]
        }
        let envelope: JSONValue = [
            "type": "control_response",
            "response": ["subtype": "success", "request_id": .string(requestID), "response": response],
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(envelope) else { return nil }
        line.append(0x0A)
        return line
    }

    /// nil when no question reads, so the prompt falls back to a plain tool card.
    private static func questions(in input: JSONValue) -> [AgentQuestion]? {
        let questions = (input["questions"]?.arrayValue ?? []).compactMap { item -> AgentQuestion? in
            guard let text = item["question"]?.stringValue else { return nil }
            let options = (item["options"]?.arrayValue ?? []).compactMap { option -> AgentQuestion.Option? in
                option["label"]?.stringValue.map {
                    AgentQuestion.Option(label: $0, detail: option["description"]?.stringValue)
                }
            }
            return AgentQuestion(question: text, header: item["header"]?.stringValue, options: options,
                                 allowsMultiple: item["multiSelect"]?.boolValue ?? false)
        }
        return questions.isEmpty ? nil : questions
    }
}
