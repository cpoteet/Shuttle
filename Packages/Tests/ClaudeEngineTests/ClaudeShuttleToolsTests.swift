import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

private extension ClaudeShuttleTools {
    mutating func receive(_ message: JSONValue, requestID: String) -> (reply: Data?, events: [EngineEvent]) {
        receive(message, requestID: requestID) { _, _ in FamilyAnswer(text: "list") }
    }
}

@Suite struct ClaudeShuttleToolsTests {
    private static func request(_ method: String, id: JSONValue? = 1, _ parameters: JSONValue = [:]) -> JSONValue {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method), "params": parameters]
        if let id { message["id"] = id }
        return .object(message)
    }

    private static func call(_ name: String, _ arguments: JSONValue, id: JSONValue = 2) -> JSONValue {
        request("tools/call", id: id, ["name": .string(name), "arguments": arguments,
                                       "_meta": ["claudecode/toolUseId": "toolu_1", "progressToken": 2]])
    }

    /// The JSON-RPC answer in `line`, which has to be one line that answers `requestID`.
    private static func answer(_ line: Data?, to requestID: String = "r") throws -> JSONValue {
        let line = try #require(line)
        #expect(line.last == 0x0A && line.dropLast().firstIndex(of: 0x0A) == nil)
        let value = try JSONDecoder().decode(JSONValue.self, from: line)
        #expect(value["type"] == "control_response")
        #expect(value["response"]?["subtype"] == "success")
        #expect(value["response"]?["request_id"] == .string(requestID))
        let answer = try #require(value["response"]?["response"]?["mcp_response"])
        #expect(answer["jsonrpc"] == "2.0")
        return answer
    }

    private static func tools(_ role: FamilyRole?) throws -> [JSONValue] {
        var family = ClaudeShuttleTools(role: role)
        let (reply, events) = family.receive(request("tools/list"), requestID: "r")
        #expect(events.isEmpty)
        return try #require(try answer(reply)["result"]?["tools"]?.arrayValue)
    }

    private static func requested(_ arguments: JSONValue) -> FamilyRequest.Kind? {
        var family = ClaudeShuttleTools(role: .parent)
        let (reply, events) = family.receive(call("start_session", arguments), requestID: "r")
        guard reply == nil, case .familyRequested(let request)? = events.first else { return nil }
        return request.kind
    }

    @Test(arguments: [FamilyRole.parent, .child])
    func initializeTakesTheCLIsProtocolAndSaysWhatTheToolsAreFor(role: FamilyRole) throws {
        var family = ClaudeShuttleTools(role: role)
        let (reply, events) = family.receive(Self.request("initialize", id: 0, ["protocolVersion": "2025-11-25"]),
                                             requestID: "r")
        #expect(events.isEmpty)
        let answer = try Self.answer(reply)
        #expect(answer["id"] == 0)
        let result = try #require(answer["result"])
        #expect(result["protocolVersion"] == "2025-11-25")
        #expect(result["capabilities"] == ["tools": [:]])
        #expect(result["serverInfo"]?["name"] == "shuttle")
        let instructions = try #require(result["instructions"]?.stringValue)
        #expect(instructions.contains("mcp__shuttle__family") && instructions.contains("SendMessage"))
        #expect(instructions.contains("mcp__shuttle__start_session") == (role == .parent))
    }

    @Test(arguments: [0, 7, "text-id"] as [JSONValue])
    func theIDComesBackAsItWas(id: JSONValue) throws {
        var family = ClaudeShuttleTools(role: .parent)
        let ping = family.receive(Self.request("ping", id: id), requestID: "r").reply
        #expect(try Self.answer(ping)["id"] == id)
        _ = family.receive(Self.call("family", [:], id: id), requestID: "c")
        let line = family.answer("c", with: FamilyAnswer(text: "ok"))
        #expect(try Self.answer(line, to: "c")["id"] == id)
        if id == 0 { #expect(String(decoding: line ?? Data(), as: UTF8.self).contains(#""id":0,"#)) }
    }

    @Test func aNotificationIsAnsweredAndChangesNothing() throws {
        var family = ClaudeShuttleTools(role: .child)
        let (reply, events) = family.receive(Self.request("notifications/initialized", id: nil), requestID: "r")
        #expect(events.isEmpty)
        let answer = try Self.answer(reply)
        #expect(answer["id"] == 0 && answer["result"] == [:])
    }

    @Test func anUnknownMethodIsAnError() throws {
        var family = ClaudeShuttleTools(role: .parent)
        let (reply, events) = family.receive(Self.request("resources/list"), requestID: "r")
        #expect(events.isEmpty)
        let answer = try Self.answer(reply)
        #expect(answer["error"]?["code"] == -32601 && answer["result"] == nil && answer["id"] == 1)
        let empty = family.receive([:], requestID: "r").reply
        #expect(try Self.answer(empty)["error"]?["code"] == -32601)
    }

    // MARK: - The tools

    @Test func onlyAParentStartsSessions() throws {
        #expect(try Self.tools(.parent).map { $0["name"] } == ["update_checklist", "start_session", "family"])
        #expect(try Self.tools(.child).map { $0["name"] } == ["update_checklist", "family"])

        var child = ClaudeShuttleTools(role: .child)
        let (reply, events) = child.receive(Self.call("start_session", ["title": "T", "prompt": "P"]), requestID: "r")
        #expect(events.isEmpty)
        #expect(try Self.answer(reply)["error"]?["code"] == -32602)
    }

    @Test func aSessionInNoFamilyHasOnlyTheChecklist() throws {
        #expect(try Self.tools(nil).map { $0["name"] } == ["update_checklist"])
        var tools = ClaudeShuttleTools(role: nil)
        let hello = try Self.answer(tools.receive(Self.request("initialize"), requestID: "r").reply)
        #expect(hello["result"]?["serverInfo"]?["name"] == "shuttle" && hello["result"]?["instructions"] == nil)
        for name in ["start_session", "family"] {
            let (reply, events) = tools.receive(Self.call(name, ["title": "T", "prompt": "P"]), requestID: "r")
            #expect(events.isEmpty)
            #expect(try Self.answer(reply)["error"]?["code"] == -32602)
        }
    }

    /// Deferred, it would come too late for a request that is done in one message.
    @Test(arguments: [nil, FamilyRole.parent, .child])
    func onlyTheChecklistIsAlwaysLoaded(role: FamilyRole?) throws {
        let loaded = try Self.tools(role).filter { $0["_meta"]?["anthropic/alwaysLoad"] == true }
        #expect(loaded.map { $0["name"] } == ["update_checklist"])
    }

    @Test(arguments: [nil, FamilyRole.parent, .child])
    func aChecklistCallIsAnsweredAtOnce(role: FamilyRole?) throws {
        var tools = ClaudeShuttleTools(role: role)
        var heard: [(JSONValue?, String?)] = []
        let (reply, events) = tools.receive(Self.call("update_checklist", ["start": 2]), requestID: "r") {
            heard.append(($0, $1))
            return FamilyAnswer(text: "no", isError: true)
        }
        #expect(events.isEmpty && heard.count == 1 && heard[0].0 == ["start": 2] && heard[0].1 == "toolu_1")
        #expect(try Self.answer(reply)["result"] == ["content": [["type": "text", "text": "no"]], "isError": true])
    }

    @Test func theSchemasNameWhatIsRead() throws {
        let tools = try Self.tools(.parent)
        let start = try #require(tools[1]["inputSchema"])
        #expect(Set(try #require(start["properties"]?.objectValue).keys) == ["title", "prompt", "asked_by_user", "model"])
        #expect(start["required"] == ["title", "prompt", "asked_by_user"])
        let family = try #require(tools[2]["inputSchema"])
        #expect(Set(try #require(family["properties"]?.objectValue).keys) == ["wake"])
        #expect(family["required"] == nil)
    }

    @Test func theDescriptionsCarryTheRules() throws {
        let tools = try Self.tools(.parent)
        let start = try #require(tools[1]["description"]?.stringValue)
        for rule in ["does not see this conversation", "must never touch the same files", "At most four",
                     "SendMessage", "you get a report by itself"] {
            #expect(start.contains(rule), "missing: \(rule)")
        }
        let asked = tools[1]["inputSchema"]?["properties"]?["asked_by_user"]?["description"]?.stringValue
        #expect(asked?.contains("True only when the user's own words") == true)
        let family = try #require(tools[2]["description"]?.stringValue)
        #expect(family.contains("nobody of a name is reachable") && family.contains("as wake"))
    }

    // MARK: - Calls

    @Test func aStartBecomesARequest() {
        var family = ClaudeShuttleTools(role: .parent)
        let arguments: JSONValue = ["title": " Fix the\nlogin page ", "prompt": "Goal:\n\nfix it\n", "model": "opus",
                                    "asked_by_user": true]
        let (reply, events) = family.receive(Self.call("start_session", arguments), requestID: "r")
        #expect(reply == nil)
        #expect(events == [.familyRequested(FamilyRequest(
            id: "r", toolCallID: "toolu_1",
            kind: .start(title: "Fix the login page", brief: "Goal:\n\nfix it", model: "opus", isAskedFor: true)))])
    }

    @Test(arguments: [nil, false, "true", 1] as [JSONValue?])
    func onlyAClearYesCountsAsAsked(asked: JSONValue?) {
        var arguments: [String: JSONValue] = ["title": "T", "prompt": "P", "model": " "]
        arguments["asked_by_user"] = asked
        #expect(Self.requested(.object(arguments)) == .start(title: "T", brief: "P", model: nil, isAskedFor: false))
    }

    @Test(arguments: [["title": "T"], ["prompt": "P"], ["title": " ", "prompt": "P"], ["title": "T", "prompt": 3], [:]]
        as [JSONValue])
    func aStartWithoutTitleOrPromptIsTurnedDown(arguments: JSONValue) throws {
        var family = ClaudeShuttleTools(role: .parent)
        let (reply, events) = family.receive(Self.call("start_session", arguments), requestID: "r")
        #expect(events.isEmpty)
        let result = try #require(try Self.answer(reply)["result"])
        #expect(result["isError"] == true)
        #expect(result["content"]?[0]?["text"]?.stringValue?.contains("needs a title and a prompt") == true)
    }

    @Test func theFamilyIsListedOrWoken() {
        for (arguments, wake) in [([:], nil), (["wake": "Docs"], "Docs"), (["wake": ""], nil)] as [(JSONValue, String?)] {
            var family = ClaudeShuttleTools(role: .child)
            #expect(family.receive(Self.call("family", arguments), requestID: "r").events
                == [.familyRequested(FamilyRequest(id: "r", toolCallID: "toolu_1", kind: .family(wake: wake)))])
        }
    }

    @Test func anAnswerGoesOutOnce() throws {
        var family = ClaudeShuttleTools(role: .parent)
        _ = family.receive(Self.call("family", [:], id: 5), requestID: "one")
        _ = family.receive(Self.call("family", [:], id: 6), requestID: "two")
        let refused = try Self.answer(family.answer("two", with: FamilyAnswer(text: "No.", isError: true)), to: "two")
        #expect(refused["id"] == 6)
        #expect(refused["result"] == ["content": [["type": "text", "text": "No."]], "isError": true])
        #expect(family.answer("two", with: FamilyAnswer(text: "again")) == nil)
        let taken = try Self.answer(family.answer("one", with: FamilyAnswer(text: "Yes.")), to: "one")
        #expect(taken["id"] == 5 && taken["result"]?["isError"] == false)
        #expect(family.answer("never", with: FamilyAnswer(text: "?")) == nil)
    }

    @Test func aCancelledCallIsWithdrawnOnce() throws {
        var family = ClaudeShuttleTools(role: .parent)
        _ = family.receive(Self.call("family", [:], id: 2), requestID: "one")
        _ = family.receive(Self.call("family", [:], id: 3), requestID: "two")
        let cancelled = Self.request("notifications/cancelled", id: nil, ["requestId": 2, "reason": "AbortError"])
        let (reply, events) = family.receive(cancelled, requestID: "r")
        #expect(try Self.answer(reply)["result"] == [:])
        #expect(events == [.familyRequestWithdrawn(id: "one")])
        #expect(family.receive(cancelled, requestID: "r").events.isEmpty)
        #expect(family.answer("one", with: FamilyAnswer(text: "late")) == nil)
        #expect(family.withdraw("two") == [.familyRequestWithdrawn(id: "two")])
        #expect(family.withdraw("two").isEmpty)
    }

    // MARK: - The wire

    @Test func initializeOffersTheToolsOnlyWhenAsked() throws {
        let plain = try JSONDecoder().decode(JSONValue.self, from: ClaudeInitialize.requestLine())
        #expect(plain["request"]?["sdkMcpServers"] == nil)
        let offering = try JSONDecoder().decode(JSONValue.self,
                                                from: ClaudeInitialize.requestLine(offersTools: true))
        #expect(offering["request"]?["sdkMcpServers"] == ["shuttle"])
        #expect(offering["request"]?["askWhenAutoModeCannotCheck"] == true)
    }

    @Test func aServerMessageIsReadAndKnown() throws {
        let line = Data(#"{"type":"control_request","request_id":"r","request":{"subtype":"mcp_message","server_name":"shuttle","message":{"jsonrpc":"2.0","method":"ping","id":0}}}"#.utf8)
        guard case let .serverMessage(id, server, message)? = ClaudeWireEvent.decode(line) else {
            Issue.record("not read as a server's message")
            return
        }
        #expect(id == "r" && server == "shuttle" && message["method"] == "ping" && message["id"] == 0)
        #expect(ClaudeWireDrift.findings(in: line, decoded: true).isEmpty)

        let broken = Data(#"{"type":"control_request","request_id":"r","request":{"subtype":"mcp_message"}}"#.utf8)
        guard case .unhandledRequest("r", "mcp_message")? = ClaudeWireEvent.decode(broken) else {
            Issue.record("a message without a server is not refused")
            return
        }
    }

    // MARK: - Turns begun for another session

    @Test func aMessageFromAnotherSessionOpensAnAgentTurn() throws {
        var mapper = ClaudeEventMapper()
        let id = UUID()
        let wire = id.uuidString.lowercased()
        #expect(mapper.userMessageSent(id: wire, isFromUser: false) == [.turnStarted(.agent)])
        #expect(mapper.map(.commandLifecycle(commandID: wire, state: "started"))
            == [.userMessage(id: id, delivery: .startedForAgent)])
    }

    /// One that waited behind another turn begins its own as the agent's, and never counts as the user's.
    @Test func aWaitingMessageFromAnotherSessionStaysTheAgents() throws {
        var mapper = ClaudeEventMapper()
        #expect(mapper.userMessageSent(id: UUID().uuidString.lowercased()) == [.turnStarted(.user)])
        let id = UUID()
        let wire = id.uuidString.lowercased()
        #expect(mapper.userMessageSent(id: wire, isFromUser: false).isEmpty)
        #expect(mapper.map(.commandLifecycle(commandID: wire, state: "queued")) == [.userMessage(id: id, delivery: .queued)])
        _ = mapper.map(.result(WireResult()))
        #expect(mapper.map(.commandLifecycle(commandID: wire, state: "started"))
            == [.turnStarted(.agent), .userMessage(id: id, delivery: .startedForAgent)])
        #expect(mapper.map(.commandLifecycle(commandID: wire, state: "completed"))
            == [.userMessage(id: id, delivery: .completed)])
    }
}
