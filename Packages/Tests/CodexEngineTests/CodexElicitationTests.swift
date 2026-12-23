import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#codex-app-access
@Suite struct CodexElicitationTests {
    private typealias Harness = CodexSessionHarness

    private static let method = "mcpServer/elicitation/request"
    private static let sessionAnswer: JSONValue = [
        "action": "accept", "content": [:], "_meta": ["persist": "session"],
    ]
    private static let fullAccess: [String: JSONValue] = [
        "sandbox": ["type": "dangerFullAccess"], "approvalPolicy": CodexModes.fullAccessPolicy,
    ]

    /// As CLI 0.179.0 sends it for Calculator.
    private static func calculator(_ meta: [String: JSONValue] = [:]) -> [String: JSONValue] {
        let standard: [String: JSONValue] = [
            "codex_approval_kind": "mcp_tool_call", "connector_id": "computer-use", "connector_name": "Computer Use",
            "persist": ["session", "always"], "riskLevel": "low", "tool_name": "get_app_state",
            "tool_params": ["app": "com.apple.calculator"],
            "tool_params_display": [["display_name": "App", "name": "app", "value": "Calculator"]],
        ]
        return [
            "turnId": nil, "serverName": "cua_repl", "mode": "form",
            "message": "Allow Computer Use to use \"Calculator\"?",
            "requestedSchema": ["type": "object", "properties": [:]],
            "_meta": .object(standard.merging(meta) { $1 }),
        ]
    }

    private static func kind(_ params: [String: JSONValue]) async throws -> ApprovalRequest.Kind? {
        let harness = try await Harness.open()
        harness.request(id: 1, method, params)
        _ = await harness.card()
        return await harness.log.events.compactMap(\.approval).first?.kind
    }

    @Test func anAppRequestGetsACard() async throws {
        let title = "Allow Computer Use to use \"Calculator\"?"
        #expect(try await Self.kind(Self.calculator()) == .tool(
            name: title, summary: title, detail: "Asked by the cua_repl tool server",
            sessionRule: "everything in Calculator", switchMode: nil))
        #expect(try await Self.kind(Self.calculator(["subtitle": "Can see passwords", "persist": []])) == .tool(
            name: title, summary: title, detail: "Asked by the cua_repl tool server\nCan see passwords",
            sessionRule: nil, switchMode: nil))
    }

    @Test func anotherToolsRequestShowsWhatItWouldDo() async throws {
        let params: [String: JSONValue] = [
            "serverName": "mail", "mode": "form", "message": "Allow mail to run tool \"send\"?",
            "requestedSchema": ["type": "object", "properties": [:]],
            "_meta": ["codex_approval_kind": "mcp_tool_call", "tool_name": "send", "persist": "session",
                      "tool_params": ["to": "ann@example.com"]],
        ]
        guard case .tool(let name, let summary, _, let rule, _) = try await Self.kind(params) else {
            Issue.record("no card")
            return
        }
        #expect(name == "Allow mail to run tool \"send\"?")
        #expect(summary == "to: ann@example.com")
        #expect(rule == "every send call")
    }

    @Test func answersGoOutInTheElicitationsWords() async throws {
        let harness = try await Harness.open()
        let answers: [(ApprovalDecision, JSONValue)] = [
            (.allow, ["action": "accept", "content": [:]]), (.allowForSession, Self.sessionAnswer),
            (.deny(message: nil, interrupt: false), ["action": "decline"]),
            (.deny(message: nil, interrupt: true), ["action": "decline"]),
        ]
        for (index, (decision, result)) in answers.enumerated() {
            let id = JSONValue.number(Double(index))
            harness.request(id: id, Self.method, Self.calculator())
            #expect(await harness.card { $0.id == String(index) } == String(index))
            try await harness.session.respond(to: String(index), with: decision)
            #expect(await harness.reply(to: id)?["result"] == result)
        }
    }

    @Test func aRequestAnsweredElsewhereTakesItsCardAway() async throws {
        let harness = try await Harness.open()
        harness.request(id: 1, Self.method, Self.calculator())
        #expect(await harness.card() == "1")
        harness.notify("serverRequest/resolved", ["requestId": 1])
        #expect(await harness.log.wait(for: .approvalWithdrawn(id: "1")))
    }

    @Test func aFormAsksForEveryField() async throws {
        let harness = try await Harness.open()
        harness.request(id: 1, Self.method, [
            "serverName": "mail", "mode": "form", "message": "Set up mail", "requestedSchema": [
                "type": "object", "required": ["name", "how", "days", "tags", "daily"], "properties": [
                    "name": ["type": "string", "title": "Name", "description": "Shown to others"],
                    "how": ["type": "string",
                            "oneOf": [["const": "o", "title": "Once"], ["const": "a", "title": "Always"]]],
                    "days": ["type": "integer"], "daily": ["type": "boolean"], "note": ["type": "string"],
                    "tags": ["type": "array", "items": ["type": "string", "enum": ["red", "blue"]]],
                ],
            ],
        ])
        #expect(await harness.card() == "1")
        guard case .questions(let questions) = await harness.log.events.compactMap(\.approval).first?.kind else {
            Issue.record("no questions")
            return
        }
        #expect(questions.map(\.header) == ["Name", "how", "days", "tags", "daily", "note"])
        #expect(questions.map(\.isOptional) == [false, false, false, false, false, true])
        #expect(questions[0].question == "Asked by the mail tool server\nSet up mail\nName (name)\nShown to others")
        #expect(questions.map { $0.options.map(\.label) }
            == [[], ["Once", "Always"], [], ["red", "blue"], ["Yes", "No"], []])
        #expect(questions.map(\.allowsMultiple) == [false, false, false, true, false, false])

        try await harness.session.send(UserInput(text: "wait"))
        #expect(await !harness.log.events.contains(.approvalWithdrawn(id: "1")))
        let answers = [["Ann"], ["Always"], ["3"], ["red", "blue"], ["No"]]
        try await harness.session.respond(to: "1", with: .answer(Dictionary(
            uniqueKeysWithValues: zip(questions.map(\.question), answers))))
        #expect(await harness.reply(to: 1)?["result"] == ["action": "accept", "content": [
            "name": "Ann", "how": "a", "days": 3, "tags": ["red", "blue"], "daily": false,
        ]])
    }

    @Test func aDeclinedFormLeavesTheTurnRunning() async throws {
        let harness = try await Harness.open()
        harness.request(id: 1, Self.method, [
            "serverName": "mail", "mode": "form", "message": "Set up mail",
            "requestedSchema": ["type": "object", "required": ["name"], "properties": ["name": ["type": "string"]]],
        ])
        #expect(await harness.card() == "1")
        try await harness.session.respond(to: "1", with: .deny(message: "The user declined to answer.",
                                                              interrupt: true))
        #expect(await harness.reply(to: 1)?["result"] == ["action": "decline"])
        #expect(await harness.requests("turn/interrupt").isEmpty)
        #expect(await harness.requests("turn/start").isEmpty)
    }

    @Test func aLinkIsShownInFull() async throws {
        let harness = try await Harness.open(thread: Self.fullAccess)
        harness.request(id: 1, Self.method, ["serverName": "mail", "mode": "url", "message": "Sign in to mail",
                                             "url": "https://example.com/in", "elicitationId": "e"])
        #expect(await harness.card() == "1")
        #expect(await harness.log.events.compactMap(\.approval).first?.kind == .tool(
            name: "Sign in to mail", summary: "https://example.com/in",
            detail: "Asked by the mail tool server\nOpen this link in your browser, then choose Allow.",
            sessionRule: nil, switchMode: nil))
        try await harness.session.respond(to: "1", with: .allow)
        #expect(await harness.reply(to: 1)?["result"] == ["action": "accept"])
        #expect(await harness.log.events.compactMap(\.approval).first?.link == URL(string: "https://example.com/in"))
    }

    @Test(arguments: ["low", "high"], ["computer-use", "mail"])
    func fullAccessApprovesNothingByItself(risk: String, connector: String) async throws {
        for mode in ["default", "plan"] {
            let harness = try await Harness.open(thread: Self.fullAccess.merging([
                "collaborationMode": ["mode": .string(mode)],
            ]) { $1 })
            harness.request(id: 1, Self.method, Self.calculator(["riskLevel": .string(risk),
                                                                "connector_id": .string(connector)]))
            #expect(await harness.card() == "1")
            #expect(await !harness.transport.written.contains { $0["method"] == nil && $0["id"] == 1 })
        }
    }

    @Test func aRequestShuttleCannotShowIsReported() async throws {
        let drift = DriftRecorder(file: nil)
        let harness = try await Harness.open(drift: drift)
        harness.request(id: 1, Self.method, ["serverName": "bank", "mode": "openai/userVerification",
                                             "title": "Confirm it's you", "description": "d", "challenge": "c"])
        #expect(await harness.log.wait { $0.contains { $0.notice?.kind == .refused } })
        #expect(await harness.log.events.compactMap(\.notice).map(\.text) == ["Shuttle refused a request from Codex: "
            + "the bank tool server asked for something Shuttle can’t show yet: “Confirm it's you”"])
        #expect(drift.entries().map(\.name) == ["request:mcpServer/elicitation/request openai/userVerification"])
        #expect(await harness.reply(to: 1)?["error"]?["code"] == -32601)
    }

    @Test func fullAccessRefusesNothingByItself() async throws {
        let harness = try await Harness.open(thread: Self.fullAccess)
        let asked: [(String, [String: JSONValue])] = [
            ("item/commandExecution/requestApproval", ["itemId": "e", "command": "rm -rf junk"]),
            ("item/fileChange/requestApproval", ["itemId": "e"]),
            ("item/permissions/requestApproval", ["permissions": ["network": ["enabled": true]]]),
        ]
        for (id, (method, params)) in asked.enumerated() {
            harness.request(id: .number(Double(id)), method, params)
            #expect(await harness.card { $0.id == String(id) } == String(id))
        }
        #expect(await !harness.transport.written.contains { $0["method"] == nil && $0["id"] != nil })
    }

    /// Under the config's `never` Codex would refuse without asking.
    @Test func aThreadOpenedWithNeverAsksFromItsFirstTurn() async throws {
        let harness = try await Harness.open(thread: [
            "sandbox": ["type": "dangerFullAccess"], "approvalPolicy": "never",
        ])
        try await harness.session.send(UserInput(text: "hello"))
        #expect(await harness.request("turn/start")?["approvalPolicy"] == CodexModes.fullAccessPolicy)
        #expect(await harness.log.events.compactMap(\.permissionMode).allSatisfy { $0 == CodexModes.fullAccess })
    }

    @Test func planOverNeverAsksToo() async throws {
        let harness = try await Harness.open(thread: [
            "sandbox": ["type": "dangerFullAccess"], "approvalPolicy": "never", "collaborationMode": ["mode": "plan"],
        ])
        try await harness.session.send(UserInput(text: "hello"))
        let turn = try #require(await harness.request("turn/start"))
        #expect(turn["approvalPolicy"] == CodexModes.fullAccessPolicy)
        #expect(turn["collaborationMode"]?["mode"] == "plan")
        #expect(await harness.log.events.compactMap(\.permissionMode).allSatisfy { $0 == CodexModes.plan })
    }
}
