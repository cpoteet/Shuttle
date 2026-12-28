import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@MainActor @Suite struct ClaudeProgressUpdateTests {
    private static func assistant(_ message: String, thinking: String, fields: String = "") -> String {
        #"{"type":"assistant","message":{"id":"\#(message)","content":[{"type":"thinking","thinking":"\#(thinking)"}]}\#(fields)}"#
    }

    private static func delta(_ index: Int, _ text: String) -> [String] {
        [#"{"type":"stream_event","event":{"type":"content_block_start","index":\#(index),"content_block":{"type":"thinking"}}}"#,
         #"{"type":"stream_event","event":{"type":"content_block_delta","index":\#(index),"delta":{"type":"thinking_delta","thinking":"\#(text)"}}}"#]
    }

    private static func model(_ lines: [String]) -> SessionModel {
        var mapper = ClaudeEventMapper()
        let model = SessionModel()
        for event in mapper.userMessageSent(id: UUID().uuidString.lowercased()) { model.apply(event) }
        for line in lines { for event in mapper.map(line: Data(line.utf8)) { model.apply(event) } }
        return model
    }

    @Test func anUpdateIsAReplyAndReasoningIsNot() {
        let model = Self.model([
            Self.assistant("m", thinking: "Weighing it"),
            Self.assistant("m", thinking: #"Halfway done.\n\n"#, fields: #","narration_block_indexes":[0]"#),
        ])
        #expect(model.items == [.thinking(id: "m#0", text: "Weighing it", durationMs: nil),
                                .assistant(id: "m#1", text: "Halfway done.")])
    }

    @Test func aStreamedUpdateLeavesNoThinkingBehind() {
        let start = #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m"}}}"#
        let model = Self.model([start] + Self.delta(0, "Weighing") + [Self.assistant("m", thinking: "Weighing it")]
            + Self.delta(1, "Halfway") + [
                Self.assistant("m", thinking: "Halfway done.", fields: #","narration_block_indexes":[0]"#),
            ])
        #expect(model.items.filter { item in
            if case .thinking(_, let text, _) = item { !text.isEmpty } else { true }
        } == [.thinking(id: "m#0", text: "Weighing it", durationMs: nil), .assistant(id: "m#1", text: "Halfway done.")])
    }

    @Test(arguments: [#","staysIfReplyIsCut":true,"thinkingDisplay":"summarized""#, #","thinkingDisplay":"updates""#])
    func aSavedUpdateIsAReply(fields: String) {
        let model = Self.model([Self.assistant("m", thinking: "Halfway done.", fields: fields)])
        #expect(model.items == [.assistant(id: "m#0", text: "Halfway done.")])
    }

    @Test func savedReasoningStaysThinking() {
        let model = Self.model([
            Self.assistant("m", thinking: "Weighing it", fields: #","thinkingDisplay":"summarized""#),
            Self.assistant("n", thinking: "", fields: #","thinkingDisplay":"updates""#),
        ])
        #expect(model.items == [.thinking(id: "m#0", text: "Weighing it", durationMs: nil),
                                .thinking(id: "n#0", text: "", durationMs: nil)])
    }

    @Test func anEmptyUpdateShowsNothing() {
        let model = Self.model([Self.assistant("m", thinking: "", fields: #","narration_block_indexes":[0]"#)])
        #expect(model.items == [.thinking(id: "m#0", text: "", durationMs: nil)])
    }

    /// Recorded: a command's edit, a message that waits behind the next command, and that command moved aside.
    @Test func aRecordedSessionShowsUpdatesChangesAndTheWaitingMessage() throws {
        let url = try #require(Bundle.module.url(forResource: "claude-send-now", withExtension: "ndjson",
                                                 subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
        let waiting = try #require(UUID(uuidString: "42a59d96-d456-4946-a555-6dd3ec50c9fe"))
        var mapper = ClaudeEventMapper()
        let model = SessionModel()
        var queuedAt: Int?, readAt: Int?
        for event in mapper.userMessageSent(id: waiting.uuidString.lowercased()) { model.apply(event) }
        for (number, line) in lines.enumerated() {
            for event in mapper.map(line: Data(line.utf8)) { model.apply(event) }
            if queuedAt == nil, model.queuedMessageIDs.contains(waiting) { queuedAt = number }
            if queuedAt != nil, readAt == nil, model.queuedMessageIDs.isEmpty { readAt = number }
        }
        let moved = try #require(lines.firstIndex { $0.contains(#""is_backgrounded":true"#) || $0.contains(#""is_backgrounded": true"#) })
        #expect(try #require(queuedAt) < moved && moved < (try #require(readAt)))

        let replies = model.items.compactMap { if case .assistant(_, let text) = $0 { text } else { nil } }
        #expect(replies.contains { $0.hasPrefix("The sed edit finished silently") })
        #expect(replies.contains { $0.hasPrefix("The Python command is still running in the background") })
        #expect(!replies.contains { $0.hasPrefix("I need to make a preamble") })

        let turn = try #require(model.turns.first)
        let shown = ChangedFiles.shown(model.items(of: turn), in: nil)
        #expect(shown.map(\.path) == ["/work/a.txt"])
        #expect(shown.first?.isFromCommand == true && shown.first?.added == 1 && shown.first?.removed == 1)
        #expect(turn.outcome == .completed)
        #expect(model.tasks.map(\.isBackground) == [true] && model.tasks.map(\.status) == [.completed])
    }
}
