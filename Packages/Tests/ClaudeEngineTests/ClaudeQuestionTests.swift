import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// What the CLI asks beside tool calls, and what it reports by itself.
@Suite struct ClaudeQuestionTests {
    private static func map(_ lines: [String], _ mapper: inout ClaudeEventMapper) -> [EngineEvent] {
        lines.flatMap { mapper.map(line: Data($0.utf8)) }
    }

    private static func map(_ lines: String...) -> [EngineEvent] {
        var mapper = ClaudeEventMapper()
        return map(lines, &mapper)
    }

    private static func notices(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case .notice(_, _, let text) = $0 { text } else { nil } }
    }

    private static func object(_ line: Data) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: line) as? NSDictionary)
    }

    // MARK: - Tool server questions

    /// The answers built here are the ones the real CLI took.
    @Test func theAnswersMatchTheCapture() throws {
        var mapper = ClaudeEventMapper()
        let sent = try String(contentsOf: #require(Bundle.module.url(
            forResource: "claude-questions.sent", withExtension: "ndjson", subdirectory: "Fixtures")), encoding: .utf8)
            .split(separator: "\n").map { try Self.object(Data($0.utf8)) }.filter { $0["type"] as? String == "control_response" }
        var requests: [ApprovalRequest] = []
        for line in try FixtureLine.lines("claude-questions") {
            requests += mapper.map(line: line).compactMap { if case .approvalRequested(let request) = $0 { request } else { nil } }
        }
        #expect(requests.count == 3 && sent.count == 3)
        guard case .questions(let fields) = requests[0].kind else {
            Issue.record("no form")
            return
        }
        #expect(fields.map(\.header) == ["Name", "Daily", "Note"])
        #expect(requests[1].kind == .tool(name: "Go ahead with the test?", summary: "Go ahead with the test?",
                                          detail: "Asked by the questions tool server", sessionRule: nil, switchMode: nil))
        #expect(requests[2].link?.absoluteString == "https://example.com/sign-in?state=abc")
        #expect(requests.map(\.takesNote) == [false, false, false])
        let decisions: [ApprovalDecision] = [
            .answer([fields[0].question: ["Ann"], fields[1].question: ["No"]]), .allow, .allow,
        ]
        for (index, decision) in decisions.enumerated() {
            let reply = mapper.reply(to: requests[index].id, with: decision)
            #expect(try Self.object(#require(reply)) == sent[index])
            #expect(mapper.reply(to: requests[index].id, with: decision) == nil)
        }
    }

    @Test func aWithdrawnQuestionTakesItsCardAway() {
        var mapper = ClaudeEventMapper()
        _ = Self.map([Self.elicitation("e1")], &mapper)
        #expect(Self.map([#"{"type":"control_cancel_request","request_id":"e1"}"#], &mapper) == [.approvalWithdrawn(id: "e1")])
        #expect(mapper.reply(to: "e1", with: .allow) == nil)
    }

    private static func elicitation(_ id: String, mode: String = "form", schema: String = "{}") -> String {
        #"{"type":"control_request","request_id":"\#(id)","request":{"subtype":"elicitation","mcp_server_name":"mail","#
            + #""message":"Set up","mode":"\#(mode)","requested_schema":\#(schema)}}"#
    }

    // MARK: - Nothing is left waiting

    private static func withSession(printing lines: [String], drift: DriftRecorder? = nil,
                                    _ body: (ClaudeLiveSession, EventLog, () -> [String]) async throws -> Void) async throws {
        try await withTempFolder { folder in
            let output = folder.appendingPathComponent("out"), input = folder.appendingPathComponent("in")
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: output)
            let session = try ClaudeLiveSession(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "cat out; exec cat > in"],
                environment: [:], folder: folder, drift: drift)
            let log = EventLog(session.events)
            let written = {
                ((try? String(contentsOf: input, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            }
            do {
                try await body(session, log, written)
            } catch {
                await session.close()
                throw error
            }
            await session.close()
        }
    }

    private static func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRequestWithoutACardGetsAnErrorAndALine() async throws {
        let drift = DriftRecorder(file: nil)
        try await Self.withSession(printing: [
            #"{"type":"control_request","request_id":"r1","request":{"subtype":"brand_new","secret":"s"}}"#,
            #"{"type":"control_request","request_id":"r2","request":{"subtype":"can_use_tool"}}"#,
            Self.elicitation("r3", mode: "device"),
        ], drift: drift) { _, log, written in
            #expect(await Self.wait { written().count == 3 })
            for (index, line) in written().enumerated() {
                let response = try #require(try Self.object(Data(line.utf8))["response"] as? NSDictionary)
                #expect(response["subtype"] as? String == "error")
                #expect(response["request_id"] as? String == "r\(index + 1)")
            }
            #expect(await log.wait { Self.notices($0).count == 3 })
            #expect(Self.notices(log.events) == [
                "Shuttle refused a request from Claude Code: it asked for something Shuttle can’t show yet (brand_new).",
                "Shuttle refused a request from Claude Code: it asked to use a tool in a way Shuttle can’t read.",
                "Shuttle refused a request from Claude Code: a tool server asked for something Shuttle can’t show yet.",
            ])
        }
        #expect(drift.entries().map(\.name) == ["control_request:brand_new", "control_request:can_use_tool",
                                                "control_request:elicitation"])
        #expect(drift.entries().allSatisfy { $0.reason == .refused })
    }

    /// Declining a form is an answer; a no to a yes-or-no question stops the reply, as it does for a tool.
    @Test(.timeLimit(.minutes(1)))
    func onlyANoToAYesOrNoQuestionStopsTheReply() async throws {
        let form = #"{"type":"object","properties":{"name":{"type":"string"}}}"#
        try await Self.withSession(printing: [Self.elicitation("form", schema: form), Self.elicitation("plain")]) {
            session, log, written in
            #expect(await log.wait { $0.count == 2 })
            try await session.respond(to: "form", with: .deny(message: "The user declined to answer.", interrupt: true))
            #expect(await Self.wait { written().count == 1 })
            #expect(written()[0].contains(#""action":"decline""#))
            try await session.respond(to: "plain", with: .deny(message: nil, interrupt: true))
            #expect(await Self.wait { written().count == 3 })
            #expect(written()[2].contains(#""subtype":"interrupt""#))
        }
    }

    // MARK: - Auto mode without its check

    @Test func anUncheckedCallIsAllowedOnlyOnce() throws {
        var mapper = ClaudeEventMapper()
        let prompt = #"{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":"Write","#
            + #""input":{"file_path":"/a"},"auto_mode_unchecked":true,"permission_suggestions":[{"type":"addRules","#
            + #""behavior":"allow","rules":[{"toolName":"Write"}]}]}}"#
        guard case .approvalRequested(let request)? = Self.map([prompt], &mapper).first else {
            Issue.record("no card")
            return
        }
        #expect(request.kind == .tool(name: "Write", summary: "/a", detail: ClaudeApprovals.uncheckedNote,
                                      sessionRule: nil, switchMode: nil))
        let reply = String(decoding: try #require(Self.reply(&mapper, "p1")), as: UTF8.self)
        #expect(!reply.contains("updatedPermissions"))
    }

    private static func reply(_ mapper: inout ClaudeEventMapper, _ id: String) -> Data? {
        mapper.reply(to: id, with: .allowForSession)
    }

    @Test func theSessionAsksToBeAsked() throws {
        let request = try Self.object(ClaudeInitialize.requestLine())["request"] as? NSDictionary
        #expect(request == ["subtype": "initialize", "askWhenAutoModeCannotCheck": true,
                            "hooks": ["Stop": [["hookCallbackIds": ["shuttle-turn-end"]]]]])
    }

    // MARK: - Reports

    @Test func aSubagentsBlockNamesIt() {
        let started = #"{"type":"system","subtype":"task_started","task_id":"a1","task_type":"local_agent","description":"Look around"}"#
        func blocked(_ agent: String) -> String {
            #"{"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"t","message":"no"\#(agent)}"#
        }
        func requester(_ agent: String) -> String? {
            guard case .permissionDenied(_, _, _, let requester)? = Self.map(started, blocked(agent)).last else { return nil }
            return requester
        }
        #expect(requester(#","agent_id":"a1""#) == "the subagent “Look around”")
        #expect(requester(#","agent_id":"a2""#) == "a subagent")
        #expect(requester("") == nil)
    }

    @Test func serversThatDoNotWorkAreNamedOnce() {
        var mapper = ClaudeEventMapper()
        func start(_ servers: String) -> [String] {
            Self.notices(Self.map([#"{"type":"system","subtype":"init","session_id":"s","mcp_servers":[\#(servers)]}"#], &mapper))
        }
        let servers = #"{"name":"ok","status":"connected"},{"name":"plugin:mobbin:mobbin","status":"failed"},"#
            + #"{"name":"mail","status":"needs-auth"},{"name":"docs","status":"needs-auth"},{"name":"slow","status":"pending"}"#
        #expect(start(servers) == [
            "Tool servers that didn’t start: mobbin",
            "MCP servers that need you to sign in: mail, docs",
        ])
        #expect(start(servers).isEmpty)
        #expect(start(#"{"name":"slow","status":"failed"}"#) == ["Tool servers that didn’t start: slow"])
    }

    @Test func aSignInLineKnowsTheServersOwnNames() {
        var mapper = ClaudeEventMapper()
        let events = Self.map([#"{"type":"system","subtype":"init","session_id":"s","mcp_servers":["#
            + #"{"name":"plugin:mobbin:mobbin","status":"needs-auth"}]}"#], &mapper)
        #expect(events.contains(.notice(id: "server-mobbin", kind: .serversNeedSignIn(["plugin:mobbin:mobbin"]),
                                        text: "The mobbin MCP server needs you to sign in.")))
    }

    @Test(arguments: [
        ("model_refusal_fallback", "Claude Code switched from a to b for this reply, because the first model declined the request."),
        ("model_fallback", "Claude Code switched from a to b for this reply, because the first model wasn’t available."),
        ("model_consent_fallback", "Claude Code switched this session from a to b."),
    ])
    func aSwitchToAnotherModelIsShown(subtype: String, text: String) {
        #expect(Self.notices(Self.map(
            #"{"type":"system","subtype":"\#(subtype)","original_model":"a","fallback_model":"b"}"#)) == [text])
        #expect(Self.notices(Self.map(#"{"type":"system","subtype":"\#(subtype)"}"#)).first?.contains("to another model") == true)
    }
}
