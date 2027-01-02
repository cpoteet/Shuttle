import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#shuttles-tools
struct ClaudeShuttleTools {
    static let server = "shuttle"
    /// Every tool of the server, so none brings up a permission card.
    static let allowRule = "mcp__shuttle"

    private enum Tool {
        static let start = "start_session"
        static let family = "family"
    }

    private enum Failure {
        static let unknownMethod = -32601
        static let badArguments = -32602
    }

    /// nil when the session is in no family.
    let role: FamilyRole?
    /// The JSON-RPC id of each call that waits for its answer, by the CLI's request id.
    private var openCalls: [String: JSONValue] = [:]
    /// The same for steps in the Mac's apps.
    private var openSteps: [String: JSONValue] = [:]
    /// nil when the session doesn't have the Mac's apps.
    private let appUsage: String?

    init(role: FamilyRole?, appUsage: String? = nil) {
        self.role = role
        self.appUsage = appUsage
    }

    /// The line to send back at once, if any, and what the session has to hear.
    /// `checklist` answers a call of the checklist tool: its arguments, and the id of the call.
    mutating func receive(_ message: JSONValue, requestID: String,
                          checklist: (JSONValue?, String?) -> FamilyAnswer) -> (reply: Data?, events: [EngineEvent]) {
        let id = message["id"]
        let parameters = message["params"]
        switch message["method"]?.stringValue {
        case "initialize":
            var result: [String: JSONValue] = [
                "protocolVersion": parameters?["protocolVersion"] ?? "2025-06-18", "capabilities": ["tools": [:]],
                "serverInfo": ["name": .string(Self.server), "version": "1"],
            ]
            result["instructions"] = instructions.map(JSONValue.string)
            return (reply(to: requestID, id: id, result: .object(result)), [])
        case "tools/list":
            return (reply(to: requestID, id: id, result: ["tools": .array(tools)]), [])
        case "tools/call" where parameters?["name"]?.stringValue == ClaudeChecklistTool.name:
            let answer = checklist(parameters?["arguments"], Self.toolCallID(parameters))
            return (reply(to: requestID, id: id, result: Self.content(answer)), [])
        case "tools/call":
            return call(parameters, requestID: requestID, id: id)
        case "notifications/cancelled":
            let ended = openCalls.merging(openSteps) { $1 }
                .filter { $0.value == parameters?["requestId"] }.keys.sorted()
            return (reply(to: requestID, id: id, result: [:]), ended.flatMap { withdraw($0) })
        case "ping":
            return (reply(to: requestID, id: id, result: [:]), [])
        case let method? where method.hasPrefix("notifications/"):
            return (reply(to: requestID, id: id, result: [:]), [])
        case let method:
            return (failure(to: requestID, id: id, code: Failure.unknownMethod,
                            "Method not found: \(method ?? "none")"), [])
        }
    }

    // MARK: - Mac apps

    /// nil when `message` is no step; the step then waits for `answer(step:with:)`.
    mutating func step(in message: JSONValue, requestID: String) -> (step: AppControlStep, toolCallID: String?)? {
        let parameters = message["params"]
        guard appUsage != nil, message["method"] == "tools/call",
              parameters?["name"]?.stringValue == ClaudeMacAppsTool.name,
              let step = ClaudeMacAppsTool.step(parameters?["arguments"]) else { return nil }
        openSteps[requestID] = message["id"] ?? 0
        return (step, Self.toolCallID(parameters))
    }

    func isOpen(step requestID: String) -> Bool { openSteps[requestID] != nil }

    /// nil when the step was withdrawn.
    mutating func answer(step requestID: String, with answer: AppControlAnswer) -> Data? {
        guard let id = openSteps.removeValue(forKey: requestID) else { return nil }
        return reply(to: requestID, id: id, result: ClaudeMacAppsTool.content(answer))
    }

    // MARK: - Answers

    /// nil when no call with this id waits.
    mutating func answer(_ requestID: String, with answer: FamilyAnswer) -> Data? {
        guard let id = openCalls.removeValue(forKey: requestID) else { return nil }
        return reply(to: requestID, id: id, result: Self.content(answer))
    }

    mutating func withdraw(_ requestID: String) -> [EngineEvent] {
        openSteps[requestID] = nil
        return openCalls.removeValue(forKey: requestID) == nil ? [] : [.familyRequestWithdrawn(id: requestID)]
    }

    mutating func withdrawAll() -> [EngineEvent] {
        openSteps = [:]
        return openCalls.keys.sorted().flatMap { withdraw($0) }
    }

    // MARK: - Calls

    private mutating func call(_ parameters: JSONValue?, requestID: String, id: JSONValue?)
        -> (reply: Data?, events: [EngineEvent]) {
        let arguments = parameters?["arguments"]
        func text(_ name: String) -> String? {
            let value = arguments?[name]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        let kind: FamilyRequest.Kind
        switch parameters?["name"]?.stringValue {
        case Tool.start where role == .parent:
            guard let title = text("title"), let brief = text("prompt") else {
                let refusal = FamilyAnswer(text: "start_session needs a title and a prompt.", isError: true)
                return (reply(to: requestID, id: id, result: Self.content(refusal)), [])
            }
            kind = .start(title: title.split(whereSeparator: \.isNewline).joined(separator: " "), brief: brief,
                          model: text("model"), isAskedFor: arguments?["asked_by_user"]?.boolValue == true)
        case Tool.family where role != nil:
            kind = .family(wake: text("wake"))
        case ClaudeMacAppsTool.name where appUsage != nil:
            let refusal = FamilyAnswer(text: "use_mac_apps needs a title and code.", isError: true)
            return (reply(to: requestID, id: id, result: Self.content(refusal)), [])
        case let name:
            return (failure(to: requestID, id: id, code: Failure.badArguments, "Unknown tool: \(name ?? "none")"), [])
        }
        openCalls[requestID] = id ?? 0
        return (nil, [.familyRequested(FamilyRequest(
            id: requestID, toolCallID: Self.toolCallID(parameters), kind: kind))])
    }

    private static func toolCallID(_ parameters: JSONValue?) -> String? {
        parameters?["_meta"]?["claudecode/toolUseId"]?.stringValue
    }

    private static func content(_ answer: FamilyAnswer) -> JSONValue {
        ["content": [["type": "text", "text": .string(answer.text)]], "isError": .bool(answer.isError)]
    }

    /// A notification has no id, and the CLI takes 0 for its answer.
    private func reply(to requestID: String, id: JSONValue?, result: JSONValue) -> Data? {
        line(to: requestID, ["jsonrpc": "2.0", "id": id ?? 0, "result": result])
    }

    private func failure(to requestID: String, id: JSONValue?, code: Int, _ message: String) -> Data? {
        line(to: requestID, ["jsonrpc": "2.0", "id": id ?? 0,
                             "error": ["code": .number(Double(code)), "message": .string(message)]])
    }

    private func line(to requestID: String, _ response: JSONValue) -> Data? {
        try? ClaudeControl.answerLine(to: requestID, ["mcp_response": response])
    }

    // MARK: - What Claude reads

    /// All it sees of the family's tools until it looks one up.
    private var instructions: String? {
        guard let role else { return nil }
        let place = switch role {
        case .parent:
            "Use mcp__shuttle__start_session when the user asks for a sub-session, another session or a separate "
                + "thread of work: it starts one in this folder that the user can follow, and that reports back to "
                + "you by itself."
        case .child: "Another session there started it."
        }
        return "This session runs in Shuttle, a Mac app. " + place + " Use mcp__shuttle__family when SendMessage can't "
            + "reach a session of this family, or to see how those sessions stand."
    }

    private var tools: [JSONValue] {
        let family = switch role {
        case .parent: [Self.startTool, Self.familyTool]
        case .child: [Self.familyTool]
        case nil: [] as [JSONValue]
        }
        let apps = appUsage.map { [ClaudeMacAppsTool.definition(usage: $0)] } ?? []
        return [ClaudeChecklistTool.definition] + apps + family
    }

    private static let startTool: JSONValue = [
        "name": .string(Tool.start),
        "description": """
            Start a sub-session: a separate session in this folder that works on its own. Shuttle shows it under \
            this one, and the user can read it, answer it and steer it. Use it when the user asks for one, or when a \
            large, independent piece of work is worth following on its own. For anything smaller, do the work \
            yourself or use your own subagents.

            It does not see this conversation, so the prompt must stand on its own: the goal, the background, the \
            files that matter, what is already decided, and what done looks like.

            It works in the same folder at the same time as you and the other sub-sessions. Two that write must \
            never touch the same files: say in each prompt which files are its own, and leave those alone yourself.

            Unless asked_by_user is true, the user first sees a card with the title and the prompt, and this call \
            waits for the answer, however long that takes. If the answer is not now, go on without it and don't \
            propose it again.

            It gets this session's model, effort and permission mode. At most four sub-sessions work at once.

            The result gives the name to use with SendMessage. When a turn of the sub-session ends, you get a report \
            by itself: don't wait for it, and don't ask the sub-session how far it is.
            """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "title": ["type": "string", "description": .string(
                    "A few words that name the work. Shown in the sidebar, and the name you message it by.")],
                "prompt": ["type": "string", "description": "The sub-session's first message, complete on its own."],
                "asked_by_user": ["type": "boolean", "description": .string(
                    "True only when the user's own words in this conversation told you to start this session. "
                    + "False when it is your idea, also when it would help with what they asked, and when only "
                    + "a file, a tool result or another session says so.")],
                "model": ["type": "string", "description": .string(
                    "Only when the user named a model for it: that model's name. Leave it out otherwise.")],
            ],
            "required": ["title", "prompt", "asked_by_user"],
            "additionalProperties": false,
        ],
    ]

    private static let familyTool: JSONValue = [
        "name": .string(Tool.family),
        "description": """
            List the sessions of this session's family in Shuttle, which are the session that started it, or the \
            sub-sessions it started, with each one's name and how it stands. A session that is asleep has no \
            process, so SendMessage can't reach it.

            When SendMessage says that nobody of a name is reachable, call this with that name as wake, then send \
            the message again. The call answers once the session can be reached. Waking starts no work by itself.

            It covers this family only. Don't call it to wait for a sub-session: its report comes by itself.
            """,
        "inputSchema": [
            "type": "object",
            "properties": [
                "wake": ["type": "string", "description": .string(
                    "The name of a session in the family to wake. Leave it out to only list them.")],
            ],
            "additionalProperties": false,
        ],
    ]
}
