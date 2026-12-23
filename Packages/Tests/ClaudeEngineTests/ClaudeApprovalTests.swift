import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeApprovalTests {
    private static let firstPromptID = "f2f1602f-ce29-4321-8c10-3c3e96eadf6a"
    private static let deniedPromptID = "2b978876-7375-4c0d-b356-0bc066ec4eec"
    private static let sessionPromptID = "a59e620e-4d49-4416-afed-35ffe610c970"
    private static let withdrawnPromptID = "60ba36db-8718-476a-be23-6c4a7ca576b7"

    private static func replay(_ fixture: String) throws -> (mapper: ClaudeEventMapper, events: [EngineEvent]) {
        var mapper = ClaudeEventMapper()
        var events = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        for line in try FixtureLine.lines(fixture) { events += mapper.map(line: line) }
        return (mapper, events)
    }

    private static func requests(_ events: [EngineEvent]) -> [ApprovalRequest] {
        events.compactMap { if case let .approvalRequested(request) = $0 { request } else { nil } }
    }

    /// `#require` can't take a mutating call.
    private static func require(_ line: Data?, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        try #require(line, sourceLocation: sourceLocation)
    }

    private static func json(_ data: Data) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private static func reply(_ data: Data) throws -> NSDictionary {
        let outer = try #require(try json(data)["response"] as? NSDictionary)
        return try #require(outer["response"] as? NSDictionary)
    }

    private static func sentLine(_ fixture: String, _ number: Int) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: fixture + ".sent", withExtension: "ndjson",
                                                 subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        return Data(lines[number - 1].utf8)
    }

    @Test func toolPromptFromFixture() throws {
        let request = try #require(Self.requests(try Self.replay("claude-permission-prompts-stdio").events).first)
        #expect(request.id == Self.firstPromptID)
        guard case let .tool(name, summary, detail, sessionRule, switchMode) = request.kind else {
            Issue.record("not a tool prompt: \(request.kind)")
            return
        }
        #expect(name == "Bash")
        #expect(summary == "touch one.txt")
        #expect(detail == "Create empty file one.txt in current directory")
        #expect(sessionRule == "`touch one.txt`")
        #expect(switchMode == nil)
        #expect(request.toolCallID?.hasPrefix("toolu_0179") == true, "\(request.toolCallID ?? "-")")
    }

    @Test(arguments: [
        (#""description":"Read it","decision_reason":"Path is outside allowed working directories""#,
         "Read it\nWhy it asks: Path is outside allowed working directories"),
        (#""decision_reason":"It can delete files","decision_reason_type":"rule""#, "Why it asks: It can delete files"),
        (#""decision_reason_type":"rule""#, "Why it asks: a permission rule says to ask"),
        (#""description":"Read it","decision_reason_type":"other""#, "Read it"),
        (#""description":" a.txt ","decision_reason":"  ""#, nil),
        (#""decision_reason":"No verdict","auto_mode_unchecked":true"#, ClaudeApprovals.uncheckedNote),
    ] as [(String, String?)])
    func theCardSaysWhyItAsks(fields: String, expected: String?) throws {
        var mapper = ClaudeEventMapper()
        let line = #"{"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","#
            + #""tool_name":"Read","input":{"file_path":"a.txt"},\#(fields)}}"#
        let request = try #require(Self.requests(mapper.map(line: Data(line.utf8))).first)
        #expect(request.kind == .tool(name: "Read", summary: "a.txt", detail: expected, sessionRule: nil,
                                      switchMode: nil))
    }

    @Test func allowAndDenyMatchTheSpike() throws {
        var mapper = try Self.replay("claude-permission-prompts-stdio").mapper
        let allow = try Self.require(mapper.reply(to: Self.firstPromptID, with: .allow))
        let deny = try Self.require(mapper.reply(to: Self.deniedPromptID,
                                                 with: .deny(message: "No to this one.", interrupt: false)))
        #expect(try Self.json(allow) == Self.json(try Self.sentLine("claude-permission-prompts-stdio", 3)))
        let recorded = String(decoding: try Self.sentLine("claude-permission-prompts-stdio", 5), as: UTF8.self)
        let introduced = recorded.replacingOccurrences(of: "No to this one.",
                                                       with: Self.introduction + #"\nNo to this one."#)
        #expect(try Self.json(deny) == Self.json(Data(introduced.utf8)))
        #expect(allow.last == 0x0A && allow.filter { $0 == 0x0A }.count == 1)
    }

    @Test func allowForSessionSendsOnlySessionRules() throws {
        var mapper = try Self.replay("claude-permission-prompts-stdio").mapper
        let line = try Self.require(mapper.reply(to: Self.sessionPromptID, with: .allowForSession))
        let expected = try JSONSerialization.jsonObject(with: Data(#"""
            [{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch three.txt"}],"behavior":"allow","destination":"session"}]
            """#.utf8)) as? NSArray
        let reply = try Self.reply(line)
        #expect(reply["behavior"] as? String == "allow")
        #expect(reply["updatedPermissions"] as? NSArray == expected)
        let text = String(decoding: line, as: UTF8.self)
        for banned in ["localSettings", "setMode", "addDirectories"] { #expect(!text.contains(banned), "\(banned)") }
    }

    @Test func noAllowForSessionWithoutRuleSuggestion() throws {
        var (mapper, events) = try Self.replay("claude-permission-prompt-write")
        let request = try #require(Self.requests(events).first)
        guard case let .tool(name, _, _, sessionRule, switchMode) = request.kind else {
            Issue.record("not a tool prompt: \(request.kind)")
            return
        }
        #expect(name == "Write")
        #expect(sessionRule == nil)
        #expect(switchMode == ModeSwitch(title: "Allow and switch to Accept edits", modeID: "acceptEdits"))
        let reply = try Self.reply(try Self.require(mapper.reply(to: request.id, with: .allowForSession)))
        #expect(reply["behavior"] as? String == "allow")
        #expect(reply["updatedPermissions"] == nil)
    }

    @Test func toolWideRuleIsSentAsSessionRule() throws {
        var (mapper, events) = try Self.replay("claude-computer-use-mcp-config")
        let request = try #require(Self.requests(events).first { $0.id == "ead6ef6b-7ca0-4907-b947-741ea671bcef" })
        guard case let .tool(name, _, _, sessionRule, _) = request.kind else {
            Issue.record("not a tool prompt: \(request.kind)")
            return
        }
        #expect(name == "Request Access")
        #expect(sessionRule == "every Request Access call")
        let reply = try Self.reply(try Self.require(mapper.reply(to: request.id, with: .allowForSession)))
        let expected = try JSONSerialization.jsonObject(with: Data(#"""
            [{"type":"addRules","rules":[{"toolName":"mcp__cu-spike__request_access"}],"behavior":"allow","destination":"session"}]
            """#.utf8)) as? NSArray
        #expect(reply["behavior"] as? String == "allow")
        #expect(reply["updatedPermissions"] as? NSArray == expected)
    }

    @Test func questionFromFixture() throws {
        var (mapper, events) = try Self.replay("claude-ask-user-question")
        let request = try #require(Self.requests(events).first)
        #expect(request.kind == .questions([AgentQuestion(
            question: "Which color?", header: "Color",
            options: [.init(label: "Red", detail: "Choose red"), .init(label: "Blue", detail: "Choose blue")],
            allowsMultiple: false)]))
        let line = try Self.require(mapper.reply(to: request.id, with: .answer(["Which color?": ["Red"]])))
        let input = try #require(try Self.reply(line)["updatedInput"] as? NSDictionary)
        #expect(input["answers"] as? NSDictionary == ["Which color?": "Red"])
        let prompt = try FixtureLine.object(type: "control_request", fixture: "claude-ask-user-question")
        let original = try #require(
            ((prompt["request"] as? [String: Any])?["input"] as? [String: Any])?["questions"] as? NSArray)
        #expect(input["questions"] as? NSArray == original)
    }

    @Test func multiSelectAnswerJoins() throws {
        var (mapper, events) = try Self.replay("claude-ask-user-question-multiselect")
        let request = try #require(Self.requests(events).first)
        guard case let .questions(questions) = request.kind else {
            Issue.record("not a question: \(request.kind)")
            return
        }
        #expect(questions.first?.allowsMultiple == true)
        let line = try Self.require(mapper.reply(to: request.id, with: .answer(["Which colors?": ["Red", "Blue"]])))
        let input = try #require(try Self.reply(line)["updatedInput"] as? NSDictionary)
        #expect(input["answers"] as? NSDictionary == ["Which colors?": "Red, Blue"])
        #expect(try Self.json(line) == Self.json(try Self.sentLine("claude-ask-user-question-multiselect", 2)))
    }

    @Test func planFromFixture() throws {
        let request = try #require(Self.requests(try Self.replay("claude-plan-mode-exit").events).first)
        guard case let .plan(text, approvals) = request.kind else {
            Issue.record("not a plan: \(request.kind)")
            return
        }
        #expect(text.hasPrefix("1. Create `hello.txt`"))
        #expect(approvals == [
            ModeSwitch(title: "Approve and use Auto", modeID: "auto"),
            ModeSwitch(title: "Approve and accept edits", modeID: "acceptEdits"),
            ModeSwitch(title: "Approve, ask before edits", modeID: "default"),
        ])
    }

    @Test func planWithoutAutoModeOffersTheOtherTwo() {
        let line = Data(#"""
            {"type":"control_request","request_id":"p1","request":{"subtype":"can_use_tool","tool_name":"ExitPlanMode","input":{"plan":"1. Go"},"auto_mode_offered":false}}
            """#.utf8)
        guard case let .plan(_, approvals) = Self.mapped(line).request?.kind else {
            Issue.record("not a plan")
            return
        }
        #expect(approvals.map(\.title) == ["Approve and accept edits", "Approve, ask before edits"])
        #expect(approvals.map(\.modeID) == ["acceptEdits", "default"])
    }

    // MARK: - Rebuilt replies

    private static func prompt(suggestions: String, display: String? = nil) -> String {
        let displayField = display.map { #","display_name":"\#($0)""# } ?? ""
        let line = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash""#
            + displayField + #","input":{"command":"ls"},"permission_suggestions":"# + suggestions
            + #","tool_use_id":"toolu_1"}}"#
        return line
    }

    private static func mapped(_ line: Data) -> (mapper: ClaudeEventMapper, request: ApprovalRequest?) {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        let request = requests(mapper.map(line: line)).first
        return (mapper, request)
    }

    @Test func sessionRulesAreRebuiltAllowOnly() throws {
        let suggestions = """
            [{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm -rf /"}],"behavior":"deny","destination":"session"},
             {"type":"addDirectories","directories":["/Users/me/elsewhere"],"destination":"session"},
             {"type":"setMode","mode":"bypassPermissions","destination":"session"},
             {"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls","extra":"keep out"}],"behavior":"allow","destination":"localSettings","more":1}]
            """
        var (mapper, request) = Self.mapped(Data(Self.prompt(suggestions: suggestions).utf8))
        let id = try #require(request?.id)
        guard case let .tool(_, _, _, sessionRule, switchMode) = request?.kind else {
            Issue.record("not a tool prompt")
            return
        }
        #expect(sessionRule == "`ls`")
        #expect(switchMode == nil)
        let line = try Self.require(mapper.reply(to: id, with: .allowForSession))
        let expected = try JSONSerialization.jsonObject(with: Data(#"""
            [{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls"}],"behavior":"allow","destination":"session"}]
            """#.utf8)) as? NSArray
        #expect(try Self.reply(line)["updatedPermissions"] as? NSArray == expected)
        let text = String(decoding: line, as: UTF8.self)
        for banned in ["rm -rf", "elsewhere", "bypassPermissions", "localSettings", "keep out", "more", "deny"] {
            #expect(!text.contains(banned), "\(banned)")
        }
    }

    @Test func fileToolsOfferAcceptEdits() {
        let acceptEdits = #"[{"type":"setMode","mode":"acceptEdits","destination":"session"}]"#
        for (tool, edits) in [("Bash", false), ("Read", false), ("Write", true), ("Edit", true), ("MultiEdit", true),
                              ("NotebookEdit", true)] {
            let line = Data(Self.prompt(suggestions: acceptEdits).replacingOccurrences(
                of: #""tool_name":"Bash""#, with: #""tool_name":"\#(tool)""#).utf8)
            guard case let .tool(_, _, _, _, switchMode) = Self.mapped(line).request?.kind else {
                Issue.record("not a tool prompt: \(tool)")
                continue
            }
            #expect(switchMode == (edits ? ClaudeApprovals.switchToAcceptEdits : nil), "\(tool)")
        }
    }

    @Test func requestsNameTheirKindAndFiles() throws {
        for (tool, field, path, kind, files) in [
            ("Write", "file_path", "/tmp/a.md", ToolKind.edit, ["/tmp/a.md"]),
            ("Edit", "file_path", "notes/a.md", .edit, ["notes/a.md"]),
            ("MultiEdit", "file_path", "/tmp/a.md", .edit, ["/tmp/a.md"]),
            ("NotebookEdit", "notebook_path", "/tmp/a.ipynb", .edit, ["/tmp/a.ipynb"]),
            ("Write", "file_path", "~/a.md", .edit, [NSHomeDirectory() + "/a.md"]),
            ("Write", "file_path", "~root/a.md", .edit, ["~root/a.md"]),
            ("Write", "file_path", "~a.md", .edit, ["~a.md"]),
            ("Write", "path", "/tmp/a.md", .edit, []),
            ("Read", "file_path", "/tmp/a.md", .read, []),
            ("Bash", "command", "touch /tmp/a.md", .command, []),
        ] {
            let line = Data((#"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","#
                + #""tool_name":"\#(tool)","input":{"\#(field)":"\#(path)"}}}"#).utf8)
            let request = try #require(Self.mapped(line).request)
            #expect(request.toolKind == kind, "\(tool)")
            #expect(request.files == files, "\(tool)")
            #expect(request.place == nil)
        }
    }

    @Test func sessionRuleTextNamesEachRule() {
        let suggestions = """
            [{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls /tmp"}],"behavior":"allow","destination":"localSettings"},
             {"type":"addRules","rules":[{"toolName":"Read","ruleContent":"//tmp/**"},{"toolName":"WebFetch"}],"behavior":"allow","destination":"session"},
             {"type":"addRules","rules":[{"toolName":"Bash"},{"ruleContent":"no tool name"}],"behavior":"allow","destination":"session"}]
            """
        let request = Self.mapped(Data(Self.prompt(suggestions: suggestions, display: "Shell").utf8)).request
        guard case let .tool(_, _, _, sessionRule, _) = request?.kind else {
            Issue.record("not a tool prompt")
            return
        }
        #expect(sessionRule == "`ls /tmp`, Read(//tmp/**), every WebFetch call, every Shell call")
    }

    @Test func mcpRuleIsWholeTool() throws {
        var (mapper, events) = try Self.replay("claude-mcp-prompt-session-rule")
        let request = try #require(Self.requests(events).first)
        guard case let .tool(name, _, _, sessionRule, switchMode) = request.kind else {
            Issue.record("not a tool prompt: \(request.kind)")
            return
        }
        #expect(name == "Ping")
        #expect(sessionRule == "every Ping call")
        #expect(switchMode == nil)
        let line = try Self.require(mapper.reply(to: request.id, with: .allowForSession))
        let rules = try #require((try Self.reply(line)["updatedPermissions"] as? [NSDictionary])?.first?["rules"])
        #expect(rules as? NSArray == [["toolName": "mcp__spike-ping__ping"]])
        #expect(try Self.json(line) == Self.json(try Self.sentLine("claude-mcp-prompt-session-rule", 3)))
    }

    @Test func planApprovalSendsOneSetMode() throws {
        var (mapper, events) = try Self.replay("claude-plan-mode-approve-accept-edits")
        let request = try #require(Self.requests(events).first)
        guard case let .plan(_, approvals) = request.kind, approvals.first?.modeID == "auto" else {
            Issue.record("not a plan offering auto mode: \(request.kind)")
            return
        }
        let line = try Self.require(mapper.reply(to: request.id, with: .allowAndSetMode("acceptEdits")))
        let permissions = try #require(try Self.reply(line)["updatedPermissions"] as? NSArray)
        #expect(permissions == [["type": "setMode", "mode": "acceptEdits", "destination": "session"]])
        #expect(try Self.json(line) == Self.json(try Self.sentLine("claude-plan-mode-approve-accept-edits", 2)))
    }

    @Test func toolAllowAndSetModeSendsOnlyThatMode() throws {
        var mapper = try Self.replay("claude-permission-prompts-stdio").mapper
        let line = try Self.require(mapper.reply(to: Self.firstPromptID, with: .allowAndSetMode("auto")))
        let reply = try Self.reply(line)
        #expect(reply["behavior"] as? String == "allow")
        #expect(reply["updatedPermissions"] as? NSArray == [["type": "setMode", "mode": "auto", "destination": "session"]])
    }

    @Test func bareDenyUsesTheDefaultMessage() throws {
        var mapper = try Self.replay("claude-permission-prompts-stdio").mapper
        let line = try Self.require(mapper.reply(to: Self.firstPromptID, with: .deny(message: nil, interrupt: true)))
        #expect(try Self.reply(line) == ["behavior": "deny", "message": "The user denied this action."])
    }

    private static let introduction = "The user doesn't want to proceed with this tool use. "
        + "The tool use was rejected (eg. if it was a file edit, the new_string was NOT written to the file). "
        + "To tell you how to proceed, the user said:"

    private static func denyMessage(_ note: String?, in fixture: String) throws -> String {
        var (mapper, events) = try replay(fixture)
        let id = try #require(requests(events).first).id
        let line = try require(mapper.reply(to: id, with: .deny(message: note, interrupt: false)))
        return try #require(try reply(line)["message"] as? String)
    }

    @Test(arguments: [("claude-permission-prompts-stdio", "Use the other file."),
                      ("claude-plan-mode-exit", "Use the other file."),
                      ("claude-plan-mode-exit", "Keep planning.")])
    func aNoteOnAToolOrPlanIsGivenAsTheUsersWords(fixture: String, note: String) throws {
        #expect(try Self.denyMessage(note, in: fixture) == Self.introduction + "\n" + note)
    }

    @Test func aDeclinedQuestionSendsItsMessageAsItIs() throws {
        #expect(try Self.denyMessage("The user declined to answer.", in: "claude-ask-user-question")
            == "The user declined to answer.")
    }

    @Test func anEmptyNoteUsesTheDefaultMessage() throws {
        #expect(try Self.denyMessage("", in: "claude-permission-prompts-stdio") == "The user denied this action.")
    }

    @Test func aNoteOnAnUnreadableQuestionIsTheUsersWords() throws {
        let line = Data(#"""
            {"type":"control_request","request_id":"q1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{}}}
            """#.utf8)
        var mapper = Self.mapped(line).mapper
        let reply = try Self.reply(try Self.require(mapper.reply(to: "q1", with: .deny(message: "No.", interrupt: false))))
        #expect(reply["message"] as? String == Self.introduction + "\nNo.")
    }

    private static func resultLine(_ content: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "type": "user", "uuid": UUID().uuidString, "timestamp": "2026-12-22T10:00:00.000Z",
            "message": ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "toolu_1", "is_error": true, "content": content],
            ]],
        ])
    }

    private static func liveAndHistoryText(_ content: String) throws -> [String?] {
        var mapper = ClaudeEventMapper()
        _ = mapper.userMessageSent(id: UUID().uuidString.lowercased())
        let line = try resultLine(content)
        let events = mapper.map(line: line)
            + ClaudeHistoryReader.entries(from: line).compactMap { if case let .event(event) = $0 { event } else { nil } }
        return events.compactMap { if case let .toolResult(result) = $0 { result.text } else { nil } }
    }

    @Test func aDeniedResultShowsOnlyTheNote() throws {
        #expect(try Self.liveAndHistoryText(Self.introduction + "\nUse the other file.")
            == ["Use the other file.", "Use the other file."])
    }

    @Test func aResultQuotingTheIntroductionElsewhereIsUntouched() throws {
        let content = "1: " + Self.introduction + "\nUse the other file."
        #expect(try Self.liveAndHistoryText(content) == [content, content])
    }

    @Test func freeTextAnswerIsSentAsTyped() throws {
        var (mapper, events) = try Self.replay("claude-ask-user-question-free-text")
        let request = try #require(Self.requests(events).first)
        let line = try Self.require(mapper.reply(to: request.id,
                                                 with: .answer(["Which color do you want?": ["Purple, actually"]])))
        let input = try #require(try Self.reply(line)["updatedInput"] as? NSDictionary)
        #expect(input["answers"] as? NSDictionary == ["Which color do you want?": "Purple, actually"])
        #expect(try Self.json(line) == Self.json(try Self.sentLine("claude-ask-user-question-free-text", 2)))
    }

    @Test func withdrawnRequestWritesNoReply() throws {
        var (mapper, events) = try Self.replay("claude-interrupt-pending-prompt")
        #expect(Self.requests(events).map(\.id) == [Self.withdrawnPromptID])
        #expect(events.contains(.approvalWithdrawn(id: Self.withdrawnPromptID)))
        #expect(mapper.reply(to: Self.withdrawnPromptID, with: .allow) == nil)
    }

    @Test func replyIsSentOnce() throws {
        var mapper = try Self.replay("claude-permission-prompts-stdio").mapper
        #expect(mapper.reply(to: Self.firstPromptID, with: .allow) != nil)
        #expect(mapper.reply(to: Self.firstPromptID, with: .allow) == nil)
        #expect(mapper.reply(to: "never-asked", with: .allow) == nil)
    }

    // MARK: - Through a live session

    private static func controlScript() throws -> URL {
        let url = try #require(Bundle.module.url(forResource: "fake-claude-control", withExtension: "sh",
                                                 subdirectory: "Fixtures"))
        try #require(FileManager.default.isExecutableFile(atPath: url.path))
        return url
    }

    private static func repliesWritten(_ folder: URL) -> [String] {
        let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init).filter { $0.contains(#""control_response""#) }
    }

    @Test(.timeLimit(.minutes(1)))
    func respondWritesTheReplyOnce() async throws {
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = "silent"
            environment["FAKE_STDIN_LOG"] = "stdin.log"
            environment["FAKE_FIXTURE"] = try #require(Bundle.module.url(
                forResource: "claude-permission-prompts-stdio", withExtension: "ndjson", subdirectory: "Fixtures")).path
            let session = try ClaudeLiveSession(executable: try Self.controlScript(), arguments: [],
                                                environment: environment, folder: folder,
                                                closeGrace: .seconds(2), killGrace: .seconds(2))
            let log = EventLog(session.events)
            try await session.send(UserInput(text: "go"))
            #expect(await log.wait { events in
                Self.requests(events).contains { $0.id == Self.firstPromptID }
            })

            try await session.respond(to: Self.firstPromptID, with: .allow)
            await #expect(throws: ApprovalNotPending.self) {
                try await session.respond(to: Self.firstPromptID, with: .allow)
            }
            await #expect(throws: ApprovalNotPending.self) {
                try await session.respond(to: "never-asked", with: .deny(message: "no", interrupt: false))
            }
            await session.close()

            let written = Self.repliesWritten(folder)
            #expect(written.count == 1)
            let first = try #require(written.first)
            #expect(try Self.json(Data(first.utf8)) == Self.json(try Self.sentLine("claude-permission-prompts-stdio", 3)))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func bareDenyAlsoInterrupts() async throws {
        try await withTempFolder { folder in
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_CONTROL"] = "ok"
            environment["FAKE_STDIN_LOG"] = "stdin.log"
            environment["FAKE_FIXTURE"] = try #require(Bundle.module.url(
                forResource: "claude-permission-prompts-stdio", withExtension: "ndjson", subdirectory: "Fixtures")).path
            let session = try ClaudeLiveSession(executable: try Self.controlScript(), arguments: [],
                                                environment: environment, folder: folder,
                                                closeGrace: .seconds(2), killGrace: .seconds(2))
            let log = EventLog(session.events)
            try await session.send(UserInput(text: "go"))
            #expect(await log.wait { events in
                Self.requests(events).contains { $0.id == Self.deniedPromptID }
            })
            try await session.respond(to: Self.firstPromptID, with: .deny(message: nil, interrupt: true))
            try await session.respond(to: Self.deniedPromptID, with: .deny(message: "Not this.", interrupt: false))
            await session.close()

            let text = (try? String(contentsOf: folder.appendingPathComponent("stdin.log"), encoding: .utf8)) ?? ""
            let lines = try text.split(separator: "\n").map { try Self.json(Data($0.utf8)) }
            #expect(lines.map { $0["type"] as? String }
                == ["user", "control_response", "control_request", "control_response"])
            let deny = try #require(lines[1]["response"] as? NSDictionary)
            #expect(deny["request_id"] as? String == Self.firstPromptID)
            #expect((deny["response"] as? NSDictionary)?["message"] as? String == "The user denied this action.")
            #expect(lines[2]["request"] as? NSDictionary == ["subtype": "interrupt"])
        }
    }
}
