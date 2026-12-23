import Foundation
import ShuttleCore

/// A `can_use_tool` control request. Only `request_id` and `tool_name` are required.
struct WirePermissionPrompt: Decodable {
    let requestID: String
    let toolName: String
    let displayName: String?
    let input: JSONValue?
    let description: String?
    let reason: String?
    let reasonType: String?
    let suggestions: [JSONValue]
    let toolUseID: String?
    let autoModeOffered: Bool
    /// Auto mode could not run its safety check, so the user stands in for it.
    let autoModeUnchecked: Bool

    init(from decoder: Decoder) throws {
        let outer = try decoder.container(keyedBy: OuterKeys.self)
        requestID = try outer.decode(String.self, forKey: .request_id)
        let body = try outer.nestedContainer(keyedBy: BodyKeys.self, forKey: .request)
        toolName = try body.decode(String.self, forKey: .tool_name)
        displayName = body.lenient(String.self, forKey: .display_name)
        input = body.lenient(JSONValue.self, forKey: .input)
        description = body.lenient(String.self, forKey: .description)
        reason = body.lenient(String.self, forKey: .decision_reason)
        reasonType = body.lenient(String.self, forKey: .decision_reason_type)
        suggestions = body.lenient([JSONValue].self, forKey: .permission_suggestions) ?? []
        toolUseID = body.lenient(String.self, forKey: .tool_use_id)
        autoModeOffered = body.lenient(Bool.self, forKey: .auto_mode_offered) ?? false
        autoModeUnchecked = body.lenient(Bool.self, forKey: .auto_mode_unchecked) ?? false
    }

    private enum OuterKeys: String, CodingKey { case request_id, request }
    private enum BodyKeys: String, CodingKey {
        case tool_name, display_name, input, description, permission_suggestions, tool_use_id, auto_mode_offered,
             auto_mode_unchecked, decision_reason, decision_reason_type
    }
}

// See docs/notes/implementation-notes.md#approvals
enum ClaudeApprovals {
    struct Pending {
        let input: JSONValue
        let sessionRules: [JSONValue]
        let isQuestion: Bool
        /// Also for a plan without text, which is shown as a tool card.
        let isPlan: Bool
    }

    static let answerSeparator = ", "
    static let defaultDenyMessage = "The user denied this action."
    static let noteIntroduction = "The user doesn't want to proceed with this tool use. "
        + "The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). "
        + "To tell you how to proceed, the user said:"

    static let uncheckedNote = "Auto mode couldn’t run its safety check on this, so it asks you. "
        + "Allow covers this action only."

    static let switchToAcceptEdits = ModeSwitch(title: "Allow and switch to Accept edits", modeID: "acceptEdits")
    static let approveIntoAuto = ModeSwitch(title: "Approve and use Auto", modeID: "auto")
    static let planApprovals = [
        ModeSwitch(title: "Approve and accept edits", modeID: "acceptEdits"),
        ModeSwitch(title: "Approve, ask before edits", modeID: "default"),
    ]

    static func request(from prompt: WirePermissionPrompt,
                        summary: (String, JSONValue?) -> String) -> (ApprovalRequest, Pending) {
        let input = prompt.input ?? [:]
        // The CLI drops the rules and the mode of an answer to an unchecked call.
        let rules = prompt.autoModeUnchecked ? [] : allowRules(in: prompt.suggestions)
        let displayName = prompt.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? prompt.toolName
        let call = ClaudeTools.call(id: "", name: prompt.toolName, input: input)
        let kind: ApprovalRequest.Kind
        if prompt.toolName == "AskUserQuestion", let questions = questions(in: input) {
            kind = .questions(questions)
        } else if prompt.toolName == "ExitPlanMode", let plan = input["plan"]?.stringValue {
            kind = .plan(text: plan, approvals: (prompt.autoModeOffered ? [approveIntoAuto] : []) + planApprovals)
        } else {
            let editsFiles = call.kind == .edit && !prompt.autoModeUnchecked
            let shown = summary(prompt.toolName, input)
            let description = prompt.description.flatMap { repeats($0, shown, isPath: call.kind == .edit) ? nil : $0 }
            let detail = [description, whyItAsks(prompt)].compactMap { $0 }
            kind = .tool(name: displayName, summary: shown,
                         detail: detail.isEmpty ? nil : detail.joined(separator: "\n"),
                         sessionRule: sessionRuleText(rules, toolName: prompt.toolName, displayName: displayName),
                         switchMode: editsFiles ? switchToAcceptEdits : nil)
        }
        let files = call.kind == .edit ? [call.filePath].compactMap { $0 } : []
        let request = ApprovalRequest(id: prompt.requestID, toolCallID: prompt.toolUseID, kind: kind,
                                      toolKind: call.kind, files: files.map(expandingHome),
                                      changes: ClaudeProposedChange.changes(tool: prompt.toolName, input: input,
                                                                            path: files.first.map(expandingHome)))
        let sessionRules: [JSONValue] = rules.map { rule in
            var fields: [String: JSONValue] = ["toolName": .string(rule.toolName)]
            if let content = rule.ruleContent { fields["ruleContent"] = .string(content) }
            return ["type": "addRules", "rules": [.object(fields)], "behavior": "allow", "destination": "session"]
        }
        let isQuestion = if case .questions = kind { true } else { false }
        return (request, Pending(input: input, sessionRules: sessionRules, isQuestion: isQuestion,
                                isPlan: prompt.toolName == "ExitPlanMode"))
    }

    private static func whyItAsks(_ prompt: WirePermissionPrompt) -> String? {
        if prompt.autoModeUnchecked { return uncheckedNote }
        if let reason = prompt.reason.map(trimmed), !reason.isEmpty { return "Why it asks: \(reason)" }
        return prompt.reasonType == "rule" ? "Why it asks: a permission rule says to ask" : nil
    }

    /// For an edit the CLI describes it by its path, often shortened.
    private static func repeats(_ description: String, _ summary: String, isPath: Bool) -> Bool {
        let (said, shown) = (trimmed(description), trimmed(summary))
        return said == shown || (isPath && (shown.hasSuffix("/" + said) || expandingHome(said) == shown))
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Only "~" and "~/": "~name" is a relative path like any other.
    private static func expandingHome(_ path: String) -> String {
        path == "~" || path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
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
        case .allowAndSetMode(let mode):
            response = ["behavior": "allow", "updatedInput": pending.input,
                        "updatedPermissions": [["type": "setMode", "mode": .string(mode), "destination": "session"]]]
        case .deny(let message, _):
            response = ["behavior": "deny", "message": .string(denyText(message, pending: pending))]
        case .answer(let answers):
            var input = pending.input.objectValue ?? [:]
            input["answers"] = .object(answers.mapValues { .string($0.joined(separator: answerSeparator)) })
            response = ["behavior": "allow", "updatedInput": .object(input)]
        }
        return try? ClaudeControl.answerLine(to: requestID, response)
    }

    private static func denyText(_ note: String?, pending: Pending) -> String {
        guard let note, !note.isEmpty else { return defaultDenyMessage }
        return pending.isQuestion ? note : noteIntroduction + "\n" + note
    }

    private struct Rule {
        let toolName: String
        let ruleContent: String?
    }

    /// Only `toolName` and `ruleContent` of `addRules` allow suggestions; nothing else is kept.
    private static func allowRules(in suggestions: [JSONValue]) -> [Rule] {
        suggestions
            .filter { $0["type"]?.stringValue == "addRules" && $0["behavior"]?.stringValue == "allow" }
            .flatMap { $0["rules"]?.arrayValue ?? [] }
            .compactMap { rule in
                guard let toolName = rule["toolName"]?.stringValue, !toolName.isEmpty else { return nil }
                let content = rule["ruleContent"]?.stringValue
                return Rule(toolName: toolName, ruleContent: content?.isEmpty == false ? content : nil)
            }
    }

    private static func sessionRuleText(_ rules: [Rule], toolName: String, displayName: String) -> String? {
        guard !rules.isEmpty else { return nil }
        return rules.map { rule in
            switch (rule.toolName, rule.ruleContent) {
            case ("Bash", let content?): "`\(content)`"
            case (let name, let content?): "\(name)(\(content))"
            case (let name, nil): "every \(name == toolName ? displayName : name) call"
            }
        }.joined(separator: ", ")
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
