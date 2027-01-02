import ShuttleCore
import Testing
@testable import CodexEngine

/// See docs/notes/implementation-notes.md#codex-work-titles
@Suite struct CodexWorkTitleTests {
    private static let marker: JSONValue = "::browser-complete{title=\"Reached Amazon’s verification check\"}"

    private static func message(_ id: JSONValue, _ text: JSONValue) -> JSONValue {
        ["type": "agentMessage", "id": id, "text": text, "phase": "commentary"]
    }

    private static func call(_ id: JSONValue, server: JSONValue = "cua_repl") -> JSONValue {
        ["type": "mcpToolCall", "id": id, "server": server, "tool": "js", "status": "completed",
         "arguments": ["code": "1"], "result": ["content": []]]
    }

    private static func events(_ items: [JSONValue]) -> [EngineEvent] {
        CodexEventMapper.historyEntries(turns: [["id": "t1", "status": "completed", "items": .array(items)]])
            .compactMap { if case .event(let event) = $0 { event } else { nil } }
    }

    private static func titles(_ events: [EngineEvent]) -> [EngineEvent] {
        events.filter { if case .workTitle = $0 { true } else { false } }
    }

    @Test func theMarkerOfARealTurnBecomesATitleAndNeverText() throws {
        let events = try MapperHarness.run("codex-computer-use").events
        let call = try #require(events.compactMap(\.toolCall).last)
        #expect(Self.titles(events) == [.workTitle(toolCallID: call.id, "Selected Calculator app")])
        let texts = events.compactMap(\.assistantText).map(\.text)
        #expect(!texts.contains { $0.hasPrefix(":") })
        #expect(texts.last == "Done.")
    }

    @Test func aSavedThreadHasTheSameTitle() throws {
        let lines = try FixtureReplay.load("codex-computer-use")
        let turns = try #require(lines.compactMap { $0.message["result"]?["data"]?.arrayValue }
            .last { $0.first?["items"] != nil })
        let events = CodexEventMapper.historyEntries(turns: turns)
            .compactMap { if case .event(let event) = $0 { event } else { nil } }
        #expect(Self.titles(events).count == 1)
        #expect(!events.compactMap(\.assistantText).contains { $0.text.hasPrefix(":") })
    }

    @Test func aStepIsCalledWhatCodexCallsIt() throws {
        let events = try MapperHarness.run("codex-computer-use").events
        #expect(events.compactMap(\.toolCall).map(\.summary) == ["Selecting Calculator"])
    }

    @Test(arguments: [
        ("cua_repl", ["code": "1"], "js"), ("cua_repl", ["title": " "], "js"),
        ("docs", ["title": "My page"], "js"), ("cua_repl", ["title": "Loading Amazon\nin Safari"], "Loading Amazon"),
    ] as [(JSONValue, JSONValue, String)])
    func onlyComputerUseLabelsItsSteps(server: JSONValue, arguments: JSONValue, summary: String) {
        let calls = CodexItems.calls(["type": "mcpToolCall", "id": "c", "server": server, "tool": "js",
                                      "arguments": arguments])
        #expect(calls.map(\.summary) == [summary])
    }

    @Test func theTitleGoesToTheLastComputerUseCall() {
        let events = Self.events([Self.call("c1"), Self.call("c2"), Self.call("other", server: "docs"),
                                  Self.message("m1", Self.marker)])
        #expect(Self.titles(events) == [.workTitle(toolCallID: "c2", "Reached Amazon’s verification check")])
    }

    @Test func aTitleWithoutItsCallIsShownAsWords() {
        let events = Self.events([Self.message("m1", Self.marker)])
        #expect(events.compactMap(\.assistantText).map(\.text) == ["Reached Amazon’s verification check"])
    }

    @Test func anAnswerThatQuotesTheMarkerStaysAnAnswer() {
        let answer: JSONValue = ["type": "agentMessage", "id": "m1", "text": Self.marker, "phase": "final_answer"]
        let events = Self.events([Self.call("c1"), answer])
        #expect(Self.titles(events).isEmpty)
        #expect(events.compactMap(\.assistantText).map(\.text) == [Self.marker.stringValue])
    }

    @Test func aTitleNeverGoesToAnEarlierTurn() {
        let turns: [JSONValue] = [
            ["id": "t1", "status": "completed", "items": [Self.call("c1")]],
            ["id": "t2", "status": "completed", "items": [Self.message("m1", Self.marker)]],
        ]
        let history = CodexEventMapper.historyEntries(turns: turns)
            .compactMap { if case .event(let event) = $0 { event } else { nil } }
        var mapper = CodexEventMapper(threadID: "main")
        var live: [EngineEvent] = []
        for turn in turns {
            live += mapper.map(.notification(method: "turn/started", params: ["threadId": "main", "turn": turn]))
            for item in turn["items"]?.arrayValue ?? [] {
                live += mapper.map(.notification(method: "item/completed", params: [
                    "threadId": "main", "turnId": turn["id"] ?? .null, "item": item,
                ]))
            }
            live += mapper.map(.notification(method: "turn/completed", params: ["threadId": "main", "turn": turn]))
        }
        for events in [history, live] {
            #expect(Self.titles(events).isEmpty)
            #expect(events.compactMap(\.assistantText).map(\.text) == ["Reached Amazon’s verification check"])
        }
    }

    @Test(arguments: [
        "::browser-complete", "::other-marker{title=\"Hello\"}", "Codex sends ::browser-complete{title=\"Hello\"}",
        "::browser-complete{title=\"Hello\"}\n\nAnd more.",
    ])
    func anythingElseStaysText(_ text: String) {
        let events = Self.events([Self.call("c1"), Self.message("m1", .string(text))])
        #expect(events.compactMap(\.assistantText).map(\.text) == [text])
        #expect(Self.titles(events).isEmpty)
    }

    @Test func textThatOnlyBeginsLikeTheMarkerStillStreams() {
        var mapper = CodexEventMapper(threadID: "main")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "main", "turn": ["id": "t1"]]))
        func delta(_ text: JSONValue) -> [String] {
            mapper.map(.notification(method: "item/agentMessage/delta", params: [
                "threadId": "main", "turnId": "t1", "itemId": "m1", "delta": text,
            ])).compactMap(\.assistantText).map(\.text)
        }
        #expect(delta("\n::") == [])
        #expect(delta("before") == ["\n::before"])
    }

    @Test func aSubagentsRowShowsTheTitleInWords() {
        var mapper = CodexEventMapper(threadID: "main")
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "main", "turn": ["id": "t1"]]))
        _ = mapper.map(.notification(method: "item/completed", params: ["threadId": "main", "turnId": "t1", "item": [
            "type": "subAgentActivity", "id": "c1", "kind": "started", "agentThreadId": "kid", "agentPath": "/root/w",
        ]]))
        let events = mapper.map(.notification(method: "item/completed", params: [
            "threadId": "kid", "turnId": "k1", "emittedAtMs": 5000, "item": Self.message("m1", Self.marker),
        ]))
        #expect(events.compactMap(\.taskProgress?.activity) == ["Reached Amazon’s verification check"])
    }
}
