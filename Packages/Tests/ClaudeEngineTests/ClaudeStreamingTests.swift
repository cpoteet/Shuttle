import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@MainActor
@Suite struct ClaudeStreamingTests {
    nonisolated static let plain = "claude-partial-messages"
    nonisolated static let summarized = "claude-partial-messages-thinking"
    nonisolated static let interrupted = "claude-interrupt-during-text"

    private static func isStreamEvent(_ line: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any])?["type"] as? String == "stream_event"
    }

    private static func data(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    /// Every event with the line that produced it; the fixture's sent message comes first.
    private static func mapped(_ fixture: String, lines: [Data]? = nil) throws -> [(line: Data?, event: EngineEvent)] {
        var mapper = ClaudeEventMapper()
        let sent = try FixtureLine.lines(fixture + ".sent").compactMap {
            (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["uuid"] as? String
        }
        var out: [(Data?, EngineEvent)] = mapper.userMessageSent(id: sent.first ?? UUID().uuidString.lowercased())
            .map { (nil, $0) }
        for line in try lines ?? FixtureLine.lines(fixture) {
            out += mapper.map(line: line).map { (line, $0) }
        }
        return out
    }

    private static func model(_ fixture: String, lines: [Data]? = nil) throws -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        try mapped(fixture, lines: lines).forEach { model.apply($0.event) }
        return model
    }

    private static func assistants(_ model: SessionModel) -> [(id: String, text: String)] {
        model.items.compactMap { if case let .assistant(id, text) = $0 { (id, text) } else { nil } }
    }

    private static func thinkings(_ model: SessionModel) -> [(text: String, durationMs: Int?)] {
        model.items.compactMap { if case let .thinking(_, text, ms) = $0 { (text, ms) } else { nil } }
    }

    @Test func streamedAndFinalShareOneRow() throws {
        let model = try Self.model(Self.plain)
        let rows = Self.assistants(model)
        #expect(rows.count == 1)
        let text = try #require(rows.first?.text)
        #expect(text.hasPrefix("The command printed `hi`"))
        #expect(text.contains("```swift"))
        let tools = model.items.filter { if case let .tool(call, _) = $0 { call.name == "Bash" } else { false } }
        #expect(tools.count == 1)
        let thinkings = Self.thinkings(model)
        #expect(!thinkings.isEmpty)
        #expect(thinkings.allSatisfy { $0.text.isEmpty })
    }

    @Test(arguments: [plain, summarized])
    func partialFixtureEqualsItsFinalLines(_ fixture: String) throws {
        let all = try FixtureLine.lines(fixture)
        let finalOnly = all.filter { !Self.isStreamEvent($0) }
        try #require(finalOnly.count < all.count)
        let streamed = try Self.model(fixture)
        let final = try Self.model(fixture, lines: finalOnly)
        #expect(!streamed.items.isEmpty)
        #expect(streamed.items == final.items)
        #expect(streamed.turns == final.turns)
    }

    @Test func thinkingStreamsText() throws {
        let events = try Self.mapped(Self.summarized)
        let firstAssistantLine = try #require(events.firstIndex {
            guard let line = $0.line else { return false }
            return ((try? JSONSerialization.jsonObject(with: line)) as? [String: Any])?["type"] as? String == "assistant"
        })
        let early = events[..<firstAssistantLine].compactMap {
            if case let .thinking(_, text, _) = $0.event { text } else { nil }
        }
        #expect(early.contains { !$0.isEmpty })
        let model = try Self.model(Self.summarized)
        #expect(Self.thinkings(model).map(\.durationMs) == [1817, 1097])
        #expect(Self.thinkings(model).allSatisfy { !$0.text.isEmpty })
    }

    @Test(arguments: [plain, summarized])
    func deltasAccumulate(_ fixture: String) throws {
        let streamed = try Self.mapped(fixture).filter { $0.line.map(Self.isStreamEvent) ?? false }
        var texts: [String: [String]] = [:]
        for (_, event) in streamed {
            switch event {
            case let .assistantText(id, text): texts["assistant-" + id, default: []].append(text)
            case let .thinking(id, text, _): texts["thinking-" + id, default: []].append(text)
            default: break
            }
        }
        #expect(texts.keys.contains { $0.hasPrefix("assistant-") })
        for (id, list) in texts {
            #expect(!list.contains(""), "\(id) streamed an empty text")
            for (earlier, later) in zip(list, list.dropFirst()) {
                #expect(later.count > earlier.count && later.hasPrefix(earlier), "\(id): \(earlier) -> \(later)")
            }
        }
    }

    @Test func messageStartOpensAgentTurn() throws {
        let start = try FixtureLine.object(type: "stream_event", fixture: Self.plain) {
            ($0["event"] as? [String: Any])?["type"] as? String == "message_start"
        }
        var mapper = ClaudeEventMapper()
        #expect(mapper.map(line: try Self.data(start)) == [.turnStarted(.agent)])
        #expect(mapper.map(line: try Self.data(start)) == [])
    }

    @Test func subagentStreamEventsAreSkipped() throws {
        func event(_ type: String, nth: Int = 0) throws -> [String: Any] {
            try FixtureLine.object(type: "stream_event", nth: nth, fixture: Self.plain) {
                guard let event = $0["event"] as? [String: Any], event["type"] as? String == type else { return false }
                return type != "content_block_delta"
                    || (event["delta"] as? [String: Any])?["type"] as? String == "text_delta"
            }
        }
        let start = try event("message_start", nth: 1)
        let block = try event("content_block_start", nth: 3)
        var delta = try event("content_block_delta")
        try #require(((block["event"] as? [String: Any])?["content_block"] as? [String: Any])?["type"] as? String == "text")

        var subagent = ClaudeEventMapper()
        var startOfSubagent = start
        startOfSubagent["parent_tool_use_id"] = "toolu_x"
        var blockOfSubagent = block
        blockOfSubagent["parent_tool_use_id"] = "toolu_x"
        #expect(subagent.map(line: try Self.data(startOfSubagent)) == [])
        #expect(subagent.map(line: try Self.data(blockOfSubagent)) == [])

        var main = ClaudeEventMapper()
        _ = main.map(line: try Self.data(start))
        _ = main.map(line: try Self.data(block))
        var otherMessage = try #require(startOfSubagent["event"] as? [String: Any])
        otherMessage["message"] = ["id": "msg_subagent", "content": [Any]()]
        startOfSubagent["event"] = otherMessage
        #expect(main.map(line: try Self.data(startOfSubagent)) == [])
        delta["parent_tool_use_id"] = "toolu_x"
        #expect(main.map(line: try Self.data(delta)) == [])
        delta["parent_tool_use_id"] = NSNull()
        let mainID = try #require((start["event"] as? [String: Any])
            .flatMap { $0["message"] as? [String: Any] }?["id"] as? String)
        let out = main.map(line: try Self.data(delta))
        #expect(out.count == 1)
        guard case let .assistantText(id, _)? = out.first else { Issue.record("no text: \(out)"); return }
        #expect(id.hasPrefix(mainID + "#"))
    }

    @Test func interruptedStreamKeepsPartialText() throws {
        var lines = try FixtureLine.lines(Self.interrupted)
        let abortedIndex = try #require(lines.firstIndex {
            let object = (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
            let content = (object?["message"] as? [String: Any])?["content"] as? [[String: Any]]
            return object?["type"] as? String == "assistant" && content?.first?["type"] as? String == "text"
        })
        let aborted = try #require(try JSONSerialization.jsonObject(with: lines[abortedIndex]) as? [String: Any])
        let message = try #require(aborted["message"] as? [String: Any])
        let messageID = try #require(message["id"] as? String)
        let finalText = try #require((message["content"] as? [[String: Any]])?.first?["text"] as? String)
        try #require(String(data: lines[abortedIndex], encoding: .utf8)?.contains(#""aborted":true"#) == true)
        let cut = finalText.index(finalText.startIndex, offsetBy: 10)
        let parts = [String(finalText[..<cut]), String(finalText[cut..<finalText.index(cut, offsetBy: 8)])]

        func stream(_ event: [String: Any]) throws -> Data {
            try Self.data(["type": "stream_event", "event": event, "parent_tool_use_id": NSNull(),
                           "session_id": "8fc1821e-5047-4cf2-9b6c-89442f9a2cb3", "api_message_id": messageID])
        }
        let inserted = try [
            stream(["type": "message_start", "message": ["id": messageID, "type": "message", "role": "assistant",
                                                         "content": [Any]()]]),
            stream(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]]),
            stream(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": parts[0]]]),
            stream(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": parts[1]]]),
        ]
        lines.insert(contentsOf: inserted, at: abortedIndex)

        let streamedEvents = try Self.mapped(Self.interrupted, lines: lines)
        let partial = streamedEvents.compactMap { if case let .assistantText(_, text) = $0.event { text } else { nil } }
        #expect(partial.first == parts[0])
        let model = try Self.model(Self.interrupted, lines: lines)
        let rows = Self.assistants(model)
        #expect(rows.map(\.text) == [finalText])
        #expect(rows.map(\.id) == Self.assistants(try Self.model(Self.interrupted)).map(\.id))
    }
}
