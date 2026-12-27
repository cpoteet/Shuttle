import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

@Suite struct CodexForkAndEditTests {
    private static let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private static let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private static let steered = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    private static let folder = URL(fileURLWithPath: CodexSessionHarness.folder)

    private static func message(_ id: UUID) -> JSONValue {
        ["type": "userMessage", "id": "item", "clientId": .string(id.uuidString), "content": []]
    }

    private static let turns: [JSONValue] = [
        ["id": "turn-a", "items": [message(first), ["type": "agentMessage", "id": "m", "text": "ok"], message(steered)]],
        ["id": "turn-b", "items": [message(second)]],
    ]

    private static let listing: ScriptedTransport.Answer = { method, _ in
        switch method {
        case "thread/turns/list": ["result": ["data": .array(turns)]]
        case "thread/fork": ["result": CodexSessionHarness.threadAnswer()]
        default: nil
        }
    }

    @Test func aTurnIsFoundByTheMessageThatBeganIt() throws {
        #expect(try CodexTurns.beginning(with: Self.second, in: Self.turns) == "turn-b")
        #expect(try CodexTurns.last(before: Self.second, in: Self.turns) == "turn-a")
        #expect(try CodexTurns.last(before: Self.first, in: Self.turns) == nil)
        #expect(throws: CodexError.messageNotFound) { try CodexTurns.beginning(with: Self.steered, in: Self.turns) }
        #expect(throws: CodexError.messageNotFound) { try CodexTurns.last(before: UUID(), in: Self.turns) }
    }

    /// The opening request of a copy that ends before `message`.
    private static func opening(before message: UUID) async throws -> JSONValue {
        let standard = try CodexSessionHarness.standardAnswers(thread: [:])
        let transports = Mutex<[ScriptedTransport]>([])
        let engine = CodexEngine(transport: { _ in
            let transport = ScriptedTransport { listing($0, $1) ?? standard($0, $1) }
            transports.withLock { $0.append(transport) }
            return transport
        })
        let request = SessionRequest(folder: folder, permissionMode: CodexModes.fullAccess, copiedSessionID: "original",
                                     copyEndsBefore: message)
        let session = try await engine.open(request)
        await session.close()
        var written: [JSONValue] = []
        for transport in transports.withLock({ $0 }) { written += await transport.written }
        return try #require(written.last { ["thread/fork", "thread/start"].contains($0["method"]?.stringValue) })
    }

    @Test(.timeLimit(.minutes(1)))
    func aCopyEndsWithTheTurnBeforeTheMessage() async throws {
        let opening = try await Self.opening(before: Self.second)
        #expect(opening["method"] == "thread/fork")
        #expect(opening["params"]?["threadId"] == "original" && opening["params"]?["lastTurnId"] == "turn-a")
    }

    @Test(.timeLimit(.minutes(1)))
    func aCopyThatEndsBeforeTheFirstMessageIsANewThread() async throws {
        let opening = try await Self.opening(before: Self.first)
        #expect(opening["method"] == "thread/start")
        #expect(opening["params"]?["threadId"] == nil && opening["params"]?["lastTurnId"] == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func goingBackRevertsToBeforeTheTurn() async throws {
        let harness = try await CodexSessionHarness.open(answers: Self.listing)
        let result = try await harness.session.goBack(before: Self.second, past: [])
        #expect(result == WentBack(reached: Self.second))
        #expect(await harness.requests("thread/revert")
            == [["threadId": .string(CodexSessionHarness.threadID), "beforeTurnId": "turn-b"]])
        await #expect(throws: CodexError.messageNotFound) {
            try await harness.session.goBack(before: Self.steered, past: [])
        }
        await harness.session.close()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningReplyIsNeverCutOff() async throws {
        let harness = try await CodexSessionHarness.open(answers: Self.listing)
        await harness.startTurn("running")
        let result = try await harness.session.goBack(before: Self.second, past: [])
        #expect(result.reached == nil && result.problem != nil)
        #expect(await harness.requests("thread/revert").isEmpty)
        await harness.session.close()
    }

    private static func usage(total: Int, last: Int) -> [String: JSONValue] {
        func tokens(_ count: Int) -> JSONValue {
            ["totalTokens": .number(Double(count)), "inputTokens": .number(Double(count)), "cachedInputTokens": 0,
             "cacheWriteInputTokens": 0, "outputTokens": 0, "reasoningOutputTokens": 0]
        }
        return ["threadId": .string(CodexSessionHarness.threadID), "turnId": "t",
                "tokenUsage": ["total": tokens(total), "last": tokens(last), "modelContextWindow": 100_000]]
    }

    /// As Codex 0.180.0 reports it: after a revert the totals go on from those before the removed turn.
    @Test(.timeLimit(.minutes(1)))
    func tokensAreCountedFromWhereTheThreadWentBackTo() async throws {
        let harness = try await CodexSessionHarness.open(answers: Self.listing)
        for (turn, total) in [("turn-a", 100), ("turn-b", 250)] {
            await harness.startTurn(turn)
            harness.notify("thread/tokenUsage/updated", Self.usage(total: total, last: 50))
            await harness.finishTurn(turn)
        }
        _ = try await harness.session.goBack(before: Self.second, past: [])
        await harness.startTurn("turn-c")
        harness.notify("thread/tokenUsage/updated", Self.usage(total: 130, last: 30))
        harness.notify("thread/tokenUsage/updated", Self.usage(total: 170, last: 40))
        await harness.finishTurn("turn-c")
        let counted = await harness.log.events.compactMap { event -> Int? in
            if case .turnFinished(let usage) = event { usage.inputTokens } else { nil }
        }
        #expect(counted == [100, 150, 70])
        await harness.session.close()
    }
}
