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
        #expect(request.kind == .tool(name: "Bash", summary: "touch one.txt",
                                      detail: "Create empty file one.txt in current directory", canAllowForSession: true))
        #expect(request.toolCallID?.hasPrefix("toolu_0179") == true, "\(request.toolCallID ?? "-")")
    }

    @Test func allowAndDenyMatchTheSpike() throws {
        var mapper = try Self.replay("claude-permission-prompts-stdio").mapper
        let allow = try Self.require(mapper.reply(to: Self.firstPromptID, with: .allow))
        let deny = try Self.require(mapper.reply(to: Self.deniedPromptID, with: .deny(message: "No to this one.")))
        #expect(try Self.json(allow) == Self.json(try Self.sentLine("claude-permission-prompts-stdio", 3)))
        #expect(try Self.json(deny) == Self.json(try Self.sentLine("claude-permission-prompts-stdio", 5)))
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
        guard case let .tool(name, _, _, canAllowForSession) = request.kind else {
            Issue.record("not a tool prompt: \(request.kind)")
            return
        }
        #expect(name == "Write")
        #expect(!canAllowForSession)
        let reply = try Self.reply(try Self.require(mapper.reply(to: request.id, with: .allowForSession)))
        #expect(reply["behavior"] as? String == "allow")
        #expect(reply["updatedPermissions"] == nil)
    }

    @Test func toolWideRuleIsSentAsSessionRule() throws {
        var (mapper, events) = try Self.replay("claude-computer-use-mcp-config")
        let request = try #require(Self.requests(events).first { $0.id == "ead6ef6b-7ca0-4907-b947-741ea671bcef" })
        guard case let .tool(name, _, _, canAllowForSession) = request.kind else {
            Issue.record("not a tool prompt: \(request.kind)")
            return
        }
        #expect(name == "Request Access")
        #expect(canAllowForSession)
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
        guard case let .plan(text) = request.kind else {
            Issue.record("not a plan: \(request.kind)")
            return
        }
        #expect(text.hasPrefix("1. Create `hello.txt`"))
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
                try await session.respond(to: "never-asked", with: .deny(message: "no"))
            }
            await session.close()

            let written = Self.repliesWritten(folder)
            #expect(written.count == 1)
            let first = try #require(written.first)
            #expect(try Self.json(Data(first.utf8)) == Self.json(try Self.sentLine("claude-permission-prompts-stdio", 3)))
        }
    }
}
