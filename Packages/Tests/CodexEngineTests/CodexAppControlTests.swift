import Foundation
import ShuttleCore
import Synchronization
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#mac-apps-for-claude
@Suite(.timeLimit(.minutes(1))) struct CodexAppControlTests {
    private static let step = AppControlStep(title: "Opening Calculator", code: "var app = 1;")
    private static let call = "mcpServer/tool/call"

    private static func server(_ result: [String: JSONValue] = [:]) -> ScriptedTransport {
        ScriptedTransport { method, _ in
            switch method {
            case "config/read":
                ["result": ["config": ["mcp_servers": ["context7": [:]], "plugins": [
                    "chrome@openai-bundled": ["enabled": true], "unified-computer-use@openai-bundled": ["enabled": true],
                ]]]]
            case "thread/start": ["result": ["thread": ["id": "t1"]]]
            case call: result
            default: ["result": [:]]
            }
        }
    }

    private static func session(_ transports: ScriptedTransport..., limit: Duration = .seconds(60))
        -> CodexAppControlSession {
        let left = Mutex(transports)
        return CodexAppControlSession {
            let next = left.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            guard let next else { throw CodexError.cliMissing }
            return CodexConnection(transport: next, requestTimeout: limit)
        }
    }

    private static func request(_ id: Int, app: String = "com.apple.calculator", risk: String = "low",
                                persist: JSONValue = ["session", "always"]) -> JSONValue {
        ["id": .number(Double(id)), "method": "mcpServer/elicitation/request", "params": [
            "threadId": "t1", "turnId": nil, "serverName": "cua_repl", "mode": "form",
            "message": "Allow Computer Use to use \"Calculator\"?",
            "requestedSchema": ["type": "object", "properties": [:]],
            "_meta": ["connector_id": "computer-use", "persist": persist, "riskLevel": .string(risk),
                      "tool_name": "click", "tool_params": ["app": .string(app)],
                      "tool_params_display": [["display_name": "App", "name": "app", "value": "Calculator"]]],
        ]]
    }

    private static func written(_ transport: ScriptedTransport, _ matches: @Sendable (JSONValue) -> Bool) async
        -> JSONValue? {
        for _ in 0..<500 {
            if let found = await transport.written.first(where: matches) { return found }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private static func callID(_ transport: ScriptedTransport) async throws -> JSONValue {
        try #require(await written(transport) { $0["method"]?.stringValue == call }?["id"])
    }

    private static func reply(_ transport: ScriptedTransport, to id: Int) async -> JSONValue? {
        await written(transport) { $0["id"]?.numberValue == Double(id) && $0["method"] == nil }
    }

    private actor Asked {
        private(set) var cards: [ApprovalRequest.Kind] = []
        private let decision: ApprovalDecision

        init(_ decision: ApprovalDecision) { self.decision = decision }

        func decide(_ card: ApprovalRequest.Kind) -> ApprovalDecision {
            cards.append(card)
            return decision
        }

        nonisolated var ask: AskForApp { { await self.decide($0) } }
    }

    private static let never: AskForApp = { _ in .deny(message: nil, interrupt: false) }

    /// Runs one step, sends `requests` one after another while it runs, and returns what was answered to each.
    private static func answers(to requests: [JSONValue], _ asked: Asked) async throws -> [JSONValue?] {
        let transport = server()
        let session = session(transport)
        let running = Task { await session.run(step, ask: asked.ask) }
        let id = try await callID(transport)
        var answers: [JSONValue?] = []
        for request in requests {
            transport.send(request)
            answers.append(await reply(transport, to: Int(try #require(request["id"]?.numberValue)))?["result"])
        }
        transport.send(["id": id, "result": ["content": []]])
        _ = await running.value
        for line in await transport.writtenLines {
            let text = String(decoding: line, as: UTF8.self)
            #expect(!text.contains("persist") && !text.contains("turn-metadata"))
        }
        await session.stop()
        return answers
    }

    // MARK: - Steps

    @Test func aStepReturnsTextAndPictures() async throws {
        let transport = Self.server(["result": ["isError": false, "content": [
            ["type": "text", "text": "Calculator"], ["type": "image", "data": "AAAA", "mimeType": "image/jpeg"],
            ["type": "audio", "data": "BBBB", "mimeType": "audio/wav"],
        ]]])
        let session = Self.session(transport)
        #expect(await session.run(Self.step, ask: Self.never)
            == AppControlAnswer(parts: [.text("Calculator"), .picture(base64: "AAAA", mimeType: "image/jpeg")]))
        let sent = await transport.written.last?["params"]
        #expect(sent == ["threadId": "t1", "server": "cua_repl", "tool": "js",
                         "arguments": ["title": "Opening Calculator", "code": "var app = 1;"]])
        await session.stop()
    }

    @Test func onlyItsOwnServerStarts() async throws {
        let transport = Self.server(["result": ["content": []]])
        let session = Self.session(transport)
        _ = await session.run(Self.step, ask: Self.never)
        let start = try #require(await transport.written.first { $0["method"] == "thread/start" }?["params"])
        #expect(start["ephemeral"] == true && start["sandbox"] == "read-only")
        #expect(start["config"] == ["mcp_servers": ["context7": ["enabled": false]],
                                    "plugins": ["chrome@openai-bundled": ["enabled": false]], "features.apps": false])
        await session.stop()
    }

    @Test func stepsRunOneAtATimeOnOneThread() async throws {
        let transport = Self.server()
        let session = Self.session(transport)
        let first = Task { await session.run(Self.step, ask: Self.never) }
        let id = try await Self.callID(transport)
        let second = Task { await session.run(AppControlStep(title: "2", code: "2"), ask: Self.never) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await transport.written.count { $0["method"]?.stringValue == Self.call } == 1)
        transport.send(["id": id, "result": ["content": []]])
        _ = await first.value
        let next = try #require(await Self.written(transport) { $0["params"]?["arguments"]?["code"] == "2" }?["id"])
        transport.send(["id": next, "result": ["content": [["type": "text", "text": "two"]]]])
        #expect(await second.value.parts == [.text("two")])
        #expect(await transport.written.count { $0["method"] == "thread/start" } == 1)
        await session.stop()
    }

    @Test func itWaitsLongerThanOtherRequests() async throws {
        let transport = Self.server()
        let session = Self.session(transport, limit: .milliseconds(50))
        let running = Task { await session.run(Self.step, ask: Self.never) }
        let id = try await Self.callID(transport)
        try await Task.sleep(for: .milliseconds(200))
        transport.send(["id": id, "result": ["content": [["type": "text", "text": "late"]]]])
        #expect(await running.value.parts == [.text("late")])
        await session.stop()
    }

    @Test(arguments: [
        ("tool call failed for `cua_repl`: input_required did not complete within 10 MRTR rounds",
         "Too many actions in one call: some of them were done. Look at the app again, then use at most 8 per call."),
        ("unknown or expired node_repl continuation",
         "The user's answer came too late for this call, so what followed the question wasn't done. Look at the app, "
            + "then do the rest."),
        ("unknown MCP server 'cua_repl'",
         "Using Mac apps needs the ChatGPT app with Computer Use set up. Tell the user."),
    ])
    func whatWentWrongIsSaidInWords(message: String, words: String) async {
        let session = Self.session(Self.server(["error": ["code": -32603, "message": .string(message)]]))
        #expect(await session.run(Self.step, ask: Self.never) == AppControlAnswer(parts: [.text(words)], isError: true))
        await session.stop()
    }

    // MARK: - Permission

    @Test func aSessionYesCoversThatAppOnly() async throws {
        let asked = Asked(.allowForSession)
        let answers = try await Self.answers(to: [
            Self.request(1), Self.request(2), Self.request(3, app: "com.example.calculator"),
        ], asked)
        #expect(answers == Array(repeating: ["action": "accept", "content": [:]], count: 3))
        #expect(await asked.cards.count == 2)
        #expect(await asked.cards.first == .tool(
            name: "Allow Computer Use to use \"Calculator\"?", summary: "Allow Computer Use to use \"Calculator\"?",
            detail: "Asked by the cua_repl tool server", sessionRule: "everything in Calculator", switchMode: nil))
    }

    @Test func aRiskierRequestAsksAnyway() async throws {
        let asked = Asked(.allowForSession)
        _ = try await Self.answers(to: [Self.request(1), Self.request(2, risk: "high"), Self.request(3, risk: "high")], asked)
        let cards = await asked.cards
        #expect(cards.count == 3)
        guard case .tool(_, _, _, let rule, _)? = cards.last else { Issue.record("not a tool card"); return }
        #expect(rule == nil)
    }

    /// The tool then wants an answer to this very request, such as one that warns of passwords on the screen.
    @Test func aRequestThatCannotBeRememberedAsksAnyway() async throws {
        let asked = Asked(.allowForSession)
        _ = try await Self.answers(to: [Self.request(1), Self.request(2, persist: []), Self.request(3)], asked)
        #expect(await asked.cards.count == 2)
    }

    @Test func aPlainYesAsksAgain() async throws {
        let asked = Asked(.allow)
        _ = try await Self.answers(to: [Self.request(1), Self.request(2)], asked)
        #expect(await asked.cards.count == 2)
    }

    @Test func aNoReachesTheTool() async throws {
        let asked = Asked(.deny(message: nil, interrupt: false))
        #expect(try await Self.answers(to: [Self.request(1)], asked).first??["action"] == "decline")
    }

    @Test func whatItCannotShowIsRefused() async throws {
        let transport = Self.server()
        let session = Self.session(transport)
        let running = Task { await session.run(Self.step, ask: Self.never) }
        let id = try await Self.callID(transport)
        transport.send(["id": 9, "method": "item/tool/requestUserInput", "params": [:]])
        #expect(await Self.reply(transport, to: 9)?["error"]?["code"] == -32601)
        transport.send(["id": id, "result": ["content": []]])
        _ = await running.value
        await session.stop()
    }

    // MARK: - Ending

    @Test func stopWhileAskedEndsTheStep() async throws {
        let transport = Self.server()
        let session = Self.session(transport)
        let (decisions, decide) = AsyncStream.makeStream(of: ApprovalDecision.self)
        let (shown, show) = AsyncStream.makeStream(of: Void.self)
        let running = Task {
            await session.run(Self.step) { _ in
                show.yield()
                for await decision in decisions { return decision }
                return .deny(message: nil, interrupt: false)
            }
        }
        _ = try await Self.callID(transport)
        transport.send(Self.request(1))
        for await _ in shown { break }
        await session.stop()
        #expect(await running.value == AppControlAnswer(parts: [.text("The user stopped this.")], isError: true))
        let count = await transport.written.count
        decide.yield(.allow)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await transport.written.count == count)
    }

    @Test func cancellingAWaitingStepLeavesTheRunningOne() async throws {
        let transport = Self.server()
        let session = Self.session(transport)
        let first = Task { await session.run(Self.step, ask: Self.never) }
        let id = try await Self.callID(transport)
        let second = Task { await session.run(AppControlStep(title: "2", code: "2"), ask: Self.never) }
        try await Task.sleep(for: .milliseconds(50))
        second.cancel()
        try await Task.sleep(for: .milliseconds(50))
        transport.send(["id": id, "result": ["content": [["type": "text", "text": "done"]]]])
        #expect(await first.value.parts == [.text("done")])
        #expect(await second.value == AppControlAnswer(parts: [.text("The user stopped this.")], isError: true))
        #expect(await !transport.written.contains { $0["params"]?["arguments"]?["code"] == "2" })
        await session.stop()
    }

    @Test func cancellingTheRunningStepEndsItAndTheNextOneConnectsAgain() async throws {
        let first = Self.server(), second = Self.server(["result": ["content": [["type": "text", "text": "two"]]]])
        let session = Self.session(first, second)
        let running = Task { await session.run(Self.step, ask: Self.never) }
        _ = try await Self.callID(first)
        let waiting = Task { await session.run(AppControlStep(title: "2", code: "2"), ask: Self.never) }
        try await Task.sleep(for: .milliseconds(50))
        running.cancel()
        #expect(await running.value.parts == [.text("The user stopped this.")])
        #expect(await first.waitUntilEnded())
        #expect(await waiting.value.parts == [.text("two")])
        await session.stop()
    }

    @Test func aStepAfterAnUnknownFailureConnectsAgain() async throws {
        let first = Self.server(["error": ["code": -32603, "message": "the tool server went away"]])
        let second = Self.server(["result": ["content": [["type": "text", "text": "back"]]]])
        let session = Self.session(first, second)
        let failed = await session.run(Self.step, ask: Self.never)
        #expect(failed.isError && failed.parts == [.text("Codex did not accept the request: the tool server went away. "
            + "Start again with getApp.")])
        #expect(await first.waitUntilEnded())
        #expect(await session.run(Self.step, ask: Self.never).parts == [.text("back")])
        await session.stop()
    }

    @Test func aConnectionNobodyUsesCloses() async throws {
        let transport = Self.server(["result": ["content": []]])
        let session = CodexAppControlSession(idleLimit: .milliseconds(50)) { CodexConnection(transport: transport) }
        _ = await session.run(Self.step, ask: Self.never)
        #expect(await transport.waitUntilEnded())
    }

    @Test func restWaitsForTheStep() async throws {
        let transport = Self.server()
        let session = Self.session(transport)
        let running = Task { await session.run(Self.step, ask: Self.never) }
        let id = try await Self.callID(transport)
        await session.rest()
        transport.send(["id": id, "result": ["content": [["type": "text", "text": "done"]]]])
        #expect(await running.value.parts == [.text("done")])
        #expect(await transport.waitUntilEnded())
    }

    @Test func aStepAfterRestConnectsAgainAndKeepsTheYes() async throws {
        let first = Self.server(), second = Self.server()
        let session = Self.session(first, second)
        let asked = Asked(.allowForSession)
        for transport in [first, second] {
            let running = Task { await session.run(Self.step, ask: asked.ask) }
            let id = try await Self.callID(transport)
            transport.send(Self.request(1))
            #expect(await Self.reply(transport, to: 1)?["result"]?["action"] == "accept")
            transport.send(["id": id, "result": ["content": []]])
            #expect(await !running.value.isError)
            await session.rest()
            #expect(await transport.waitUntilEnded())
        }
        #expect(await asked.cards.count == 1)
    }

    @Test func aStepAfterTheServerDiedConnectsAgain() async throws {
        let first = Self.server(), second = Self.server(["result": ["content": [["type": "text", "text": "back"]]]])
        let session = Self.session(first, second)
        let running = Task { await session.run(Self.step, ask: Self.never) }
        _ = try await Self.callID(first)
        await first.end()
        #expect(await running.value.parts == [.text("The connection to the Mac's apps was lost. Start again with getApp.")])
        #expect(await session.run(Self.step, ask: Self.never).parts == [.text("back")])
        await session.stop()
    }

    // MARK: - What it needs

    @Test func stateNamesWhatIsMissing() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "apps-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func state(installed: Bool) async -> AppControlState {
            await CodexAppControl(codexHome: home, isInstalled: { installed }, connect: { throw CodexError.closed }).state()
        }
        #expect(await state(installed: false) == .missing("Needs Codex"))
        #expect(await state(installed: true) == .missing("Needs the ChatGPT app"))
        let version = home.appending(path: "plugins/cache/openai-bundled/unified-computer-use/26.1")
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        func name(_ command: String) throws {
            try Data(#"{"mcpServers":{"cua_repl":{"command":"\#(command)"}}}"#.utf8)
                .write(to: version.appending(path: ".mcp.json"))
        }
        try name("/Applications/Gone.app/node_repl")
        #expect(await state(installed: true) == .missing("Needs the ChatGPT app"))
        try name("/bin/sh")
        #expect(await state(installed: true) == .ready)
    }
}
