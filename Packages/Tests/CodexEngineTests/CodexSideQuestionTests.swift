import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexSideQuestionTests {
    private static let side = CodexSideQuestion(threadID: "main", folder: URL(fileURLWithPath: "/p"),
                                                instructions: "Show it.", config: ["tools": [:]], model: "gpt-6-luna", effort: "low",
                                                serviceTier: "priority")

    @Test func theCopyIsThrowawayReadOnlyAndOtherwiseLikeTheThread() {
        #expect(Self.side.forkParams == [
            "threadId": "main", "ephemeral": true, "excludeTurns": true, "cwd": "/p", "sandbox": "read-only",
            "approvalPolicy": "never", "config": ["tools": [:]], "model": "gpt-6-luna",
            "serviceTier": "priority", "developerInstructions": "Show it.",
        ])
    }

    @Test func thePromptCarriesTheEarlierAnswers() {
        let first = CodexSideQuestion.prompt("Why?", after: [])
        #expect(first.hasSuffix("Side question: Why?") && !first.contains("Earlier"))
        let next = CodexSideQuestion.prompt("And?", after: [SideExchange(question: "Why?", answer: "So.")])
        #expect(next.contains("Question: Why?\nAnswer: So.") && next.hasSuffix("Side question: And?"))
    }

    private static func transport(sandbox: String) -> ScriptedTransport {
        ScriptedTransport { method, _ in
            guard method == "thread/fork" else { return ["result": [:]] }
            return ["result": ["thread": ["id": "copy"], "sandbox": ["type": .string(sandbox)]]]
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theAnswerIsTheCopysLastMessage() async throws {
        let transport = Self.transport(sandbox: "readOnly")
        let scratch = CodexScratchThread { CodexConnection(transport: transport) }
        let asking = Task { try await scratch.answer("Why?", after: [], about: Self.side) }
        let written = try #require(await transport.waitForWrites(4))
        #expect(written.compactMap { $0["method"]?.stringValue }
            == ["initialize", "initialized", "thread/fork", "turn/start"])
        #expect(written.last?["params"]?["threadId"] == "copy" && written.last?["params"]?["effort"] == "low")
        transport.send(["id": 99, "method": "item/tool/requestUserInput", "params": ["threadId": "copy"]])
        transport.send(["method": "item/completed", "params": [
            "threadId": "copy", "item": ["type": "agentMessage", "text": "Because.\n"]]])
        transport.send(["method": "turn/completed", "params": ["threadId": "copy", "turn": ["status": "completed"]]])
        #expect(try await asking.value == "Because.")
        #expect(await transport.written.contains { $0["id"] == 99 && $0["error"] != nil })
    }

    @Test(.timeLimit(.minutes(1)))
    func aCopyWithMoreAccessIsNotAsked() async throws {
        let transport = Self.transport(sandbox: "dangerFullAccess")
        let scratch = CodexScratchThread { CodexConnection(transport: transport) }
        await #expect(throws: CodexError.self) { try await scratch.answer("Why?", after: [], about: Self.side) }
        #expect(await !transport.written.contains { $0["method"] == "turn/start" })
    }

    /// Fast mode turned off here is only sent with the next message.
    @Test(.timeLimit(.minutes(1)))
    func picksTheThreadDoesNotHaveYetCount() async throws {
        let server = Self.transport(sandbox: "readOnly")
        let harness = try await CodexSessionHarness.open(
            SessionRequest(folder: URL(fileURLWithPath: "/tmp"), effort: "high", fastMode: false),
            thread: ["serviceTier": "priority"], scratch: CodexScratchThread { CodexConnection(transport: server) })
        let session = harness.session
        let asking = Task { try await session.askSideQuestion("Why?", after: []) }
        let written = try #require(await server.waitForWrites(4))
        #expect(written[2]["params"]?["serviceTier"] == "default")
        #expect(written[3]["params"]?["effort"] == "high")
        asking.cancel()
        _ = await asking.result
        await session.close()
    }
}
